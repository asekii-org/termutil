require "base64"

class TermUtil::Terminal
  # What a program asks for with OSC 1337 RequestAttention
  # (`Event::Attention`).
  enum AttentionRequest
    # Bounce or flash until the user looks (`yes`).
    Start
    # Stop asking (`no`).
    Stop
    # Bounce or flash once (`once`).
    Once
    # Show fireworks at the cursor (`fireworks`).
    Fireworks
  end

  # Returns the user variables the program set (OSC 1337 SetUserVar).
  getter user_vars = {} of String => String

  # Returns the badge format the program set (OSC 1337 SetBadgeFormat),
  # empty without a badge.
  getter badge = ""

  # The text printed between OSC 1337 CopyToClipboard and EndCopy, nil
  # outside; *general* is false for the clipboards termutil drops (find,
  # font, rule).
  @iterm_copy : {Bool, IO::Memory}? = nil

  private ATTENTION = {"yes" => AttentionRequest::Start, "no" => AttentionRequest::Stop,
                       "once" => AttentionRequest::Once, "fireworks" => AttentionRequest::Fireworks}

  # OSC 1337 (iTerm2): inline files, `Capabilities`, `ReportCellSize`,
  # `ClearScrollback`, `EndCopy`, `SetMark`, `StealFocus` and
  # `key=value` records separated by `;`.
  private def osc_iterm(arg : String, bell : Bool) : Nil
    case arg
    when "Capabilities"
      return osc_reply(bell) { |io| io << "1337;Capabilities=" << features }
    when "ReportCellSize"
      cw, ch = @cell_pixels
      return osc_reply(bell) { |io| io << "1337;ReportCellSize=" << ch.to_f << ';' << cw.to_f << ";1.0" }
    when "FileEnd"         then return iterm_file_end
    when "ClearScrollback" then return clear_scrollback
    when "EndCopy"         then return end_copy
    when "SetMark"         then return @screen.mark(RowFlags::Mark)
    when "StealFocus"      then return @events << Event::WindowOp.new(WindowAction::Focus)
    when .starts_with?("File=")
      return iterm_file(arg[5..])
    when .starts_with?("MultipartFile=")
      return iterm_multipart(arg[14..])
    when .starts_with?("FilePart=")
      return iterm_part(arg[9..])
    when .starts_with?("CopyToClipboard")
      return start_copy(arg.partition('=')[2])
    when .starts_with?("SetBadgeFormat=")
      return set_badge(arg[15..])
    when .starts_with?("ReportVariable=")
      return report_variable(arg[15..], bell)
    end
    arg.split(';').each do |record|
      key, _, val = record.partition('=')
      case key
      when "SetUserVar"       then set_user_var(val)
      when "CurrentDir"       then local_cwd(val)
      when "CursorShape"      then iterm_cursor(val)
      when "RequestAttention" then ATTENTION[val]?.try { |a| @events << Event::Attention.new(a) }
      end
    end
  end

  # `SetUserVar=name=base64`; no `=value` unsets.
  private def set_user_var(val : String) : Nil
    name, eq, data = val.partition('=')
    return if name.empty?
    if eq.empty?
      @user_vars.delete(name)
      @events << Event::UserVar.new(name, nil)
    else
      value = String.new(Base64.decode(data)).scrub rescue return
      @user_vars[name] = value
      @events << Event::UserVar.new(name, value)
    end
  end

  # `CursorShape=0` block, `1` bar, `2` underline; blinking stays as it
  # was.
  private def iterm_cursor(val : String) : Nil
    base = {"0" => 2, "1" => 6, "2" => 4}[val]? || return
    blinking = @cursor_style == 0 || @cursor_style.odd?
    @cursor_style = blinking ? base - 1 : base
  end

  private def set_badge(data : String) : Nil
    format = String.new(Base64.decode(data)).scrub rescue return
    format = format.delete(&.control?)
    return if format == @badge
    @badge = format
    @events << Event::Badge.new(format)
  end

  # `ReportVariable=base64 name`: answers `user.*` variables and
  # `session.columns`, `session.rows` and `session.path`; others are empty.
  private def report_variable(data : String, bell : Bool) : Nil
    name = String.new(Base64.decode(data)).scrub rescue return
    value = case name
            when .starts_with?("user.") then @user_vars[name[5..]]?
            when "session.columns"      then cols.to_s
            when "session.rows"         then rows.to_s
            when "session.path"         then working_path
            end
    osc_reply(bell) { |io| io << "1337;ReportVariable=" << Base64.strict_encode(value || "") }
  end

  # The local path of `#working_directory`, nil when it is not a
  # `file://` URI.
  private def working_path : String?
    uri = @working_directory || return
    return unless uri.starts_with?("file://")
    parsed = URI.parse(uri) rescue return
    URI.decode(parsed.path).presence
  end

  # `CopyToClipboard=name`: what follows up to `EndCopy` is not shown; it
  # goes to the clipboard (*name* empty or `general`), the other named
  # clipboards drop it.
  private def start_copy(name : String) : Nil
    @iterm_copy = {name.empty? || name == "general", IO::Memory.new}
  end

  private def end_copy : Nil
    return unless copy = @iterm_copy
    @iterm_copy = nil
    general, io = copy
    @events << Event::Clipboard.new("c", String.new(io.to_slice).scrub) if general
  end

  private def copy_rune(rune : UInt32) : Nil
    return unless copy = @iterm_copy
    io = copy[1]
    io << (rune.unsafe_chr) if io.bytesize < CLIPBOARD_LIMIT
  end

  private def copy_bytes(bytes : Bytes) : Nil
    return unless copy = @iterm_copy
    io = copy[1]
    io.write(bytes[0, Math.min(bytes.size, CLIPBOARD_LIMIT - io.bytesize)]) if io.bytesize < CLIPBOARD_LIMIT
  end

  private def reset_iterm : Nil
    @user_vars.clear
    @iterm_copy = nil
    return if @badge.empty?
    @badge = ""
    @events << Event::Badge.new("")
  end
end
