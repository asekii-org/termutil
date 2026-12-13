require "uri"
require "base64"

class TermUtil::Terminal
  # Returns the working directory the program told (OSC 7), nil before.
  getter working_directory : String? = nil

  # Operating system commands.
  private def osc(code : Int32, arg : String, bell : Bool) : Nil
    case code
    when 0..2
      return unless text = title_text(arg)
      set_title(text) unless code == 1
      set_icon(text) unless code == 2
    when 4                            then osc_palette(arg, bell)
    when 5                            then osc_special(arg, bell)
    when 7                            then osc_cwd(arg)
    when 8                            then osc_link(arg)
    when 9                            then osc_conemu(arg)
    when 10..12, 17, 19               then osc_dynamic(code, arg, bell)
    when 21                           then osc_color_control(arg, bell)
    when 22                           then osc_pointer(arg, bell)
    when 52                           then osc_clipboard(arg)
    when 5522                         then osc_clipboard_mime(arg)
    when 72                           then osc_dnd(arg)
    when 66                           then osc_text_size(arg)
    when 99                           then osc_kitty_notify(arg)
    when 104, 105, 110..112, 117, 119 then osc_reset_colors(code, arg)
    when 133                          then osc_mark(arg)
    when 633                          then osc_vscode(arg)
    when 777                          then osc_notify(arg)
    when 1337                         then osc_iterm(arg, bell)
    when 5113                         then @events << Event::FileTransfer.new(arg) if @options.file_transfer
    when 2254                         then osc_smooth(arg, bell)
    when 3008 # systemd context markers: nothing to show
    when 5524  then osc_activation(arg, bell)
    when 7501  then osc_program_status(arg, bell)
    when 7577  then osc_program_resume(arg)
    when 30001 then push_colors(@color_top + 1)
    when 30101 then pop_colors(@color_top)
    end
  end

  private def osc_cwd(uri : String) : Nil
    @working_directory = uri
    host = path = nil
    if uri.starts_with?("file://")
      parsed = URI.parse(uri) rescue nil
      if parsed && parsed.scheme == "file" && (p = parsed.path).starts_with?('/')
        host = parsed.host.presence
        path = URI.decode(p)
      end
    end
    @events << Event::WorkingDirectory.new(uri, host, path)
  end

  # An absolute path, maybe quoted, reported as a `file://` URI (OSC 9;9,
  # OSC 1337 CurrentDir).
  private def local_cwd(path : String) : Nil
    path = path[1...-1] if path.size > 1 && path.starts_with?('"') && path.ends_with?('"')
    return unless path.starts_with?('/')
    osc_cwd("file://#{System.hostname}#{URI.encode_path(path)}")
  end

  # OSC 8: `params;uri` starts a hyperlink, an empty URI ends it.
  private def osc_link(arg : String) : Nil
    params, _, uri = arg.partition(';')
    if uri.empty?
      @screen.link = nil
      return
    end
    id = params.split(':').find(&.starts_with?("id=")).try(&.[3..]) || ""
    @screen.link = Link.new(id, uri)
  end

  # OSC 52: `targets;base64` sets the clipboard, `targets;?` asks for it.
  private def osc_clipboard(arg : String) : Nil
    targets, _, data = arg.partition(';')
    targets = "s0" if targets.empty?
    if data == "?"
      @events << Event::ClipboardRequest.new(targets)
      return
    end
    text = begin
      String.new(Base64.decode(data)).scrub
    rescue Base64::Error
      ""
    end
    @events << Event::Clipboard.new(targets, text)
  end

  # Answers an `Event::ClipboardRequest` for *targets* with *text*.
  def clipboard_reply(targets : String, text : String) : Nil
    osc_reply(false) { |io| io << "52;" << targets << ';' << Base64.strict_encode(text) }
  end

  # Returns the command line the shell reported for the command running
  # (OSC 633 E, or OSC 133 C with `cmdline_url` or `cmdline`); nil before
  # one, and again from the next prompt on.
  getter command_line : String? = nil

  # How the shell takes clicks in its prompt (OSC 133 A `click_events`):
  # 0 not at all, 1 with absolute rows, 2 with rows from the prompt's top.
  protected getter click_events = 0

  # OSC 133: shell integration marks. `A` starts a prompt (`k=s` a
  # secondary one), `P` marks one more prompt line, `B` ends the prompt,
  # `C` starts the output (with the command line as `cmdline_url=`,
  # %-escaped UTF-8, or as `cmdline=`, quoted as printf %q quotes, which
  # runs to the end), `D;code` ends the command.
  private def osc_mark(arg : String) : Nil
    kind, _, rest = arg.partition(';')
    case kind
    when "A"
      options = rest.split(';')
      if options.includes?("k=s")
        @screen.mark(RowFlags::SecondaryPrompt)
      else
        @click_events = 0
        options.each do |o|
          case o
          when "click_events=1" then @click_events = 1
          when "click_events=2" then @click_events = 2
          end
        end
        prompt_started
      end
    when "P"
      case rest.split(';').find(&.starts_with?("k=")) || "k=i"
      when "k=i"        then @screen.mark(RowFlags::Prompt)
      when "k=s", "k=c" then @screen.mark(RowFlags::SecondaryPrompt)
      end
    when "C"
      @screen.mark(RowFlags::Output)
      output_started(rest)
    when "D" then command_finished(rest.split(';').first?.try(&.to_i?))
    end
  end

  # Takes the command line from the options of an OSC 133 C mark.
  private def output_started(options : String) : Nil
    until options.empty?
      option, _, rest = options.partition(';')
      if option.starts_with?("cmdline_url=")
        @command_line = URI.decode(option.lchop("cmdline_url=")).scrub
      elsif option.starts_with?("cmdline=")
        # %q quoting escapes `;`, so the line runs to the end.
        @command_line = shell_unquote(options.lchop("cmdline=")).scrub
        return
      end
      options = rest
    end
  end

  # Undoes the quoting printf %q gives *text* in bash and zsh: backslash
  # escapes, '...', "..." and ANSI-C $'...'.
  private def shell_unquote(text : String) : String
    bytes = IO::Memory.new
    reader = Char::Reader.new(text)
    while reader.has_next?
      c = reader.current_char
      reader.next_char
      case c
      when '\\'
        if reader.has_next?
          bytes << reader.current_char
          reader.next_char
        end
      when '\''
        while reader.has_next? && reader.current_char != '\''
          bytes << reader.current_char
          reader.next_char
        end
        reader.next_char if reader.has_next?
      when '"'
        while reader.has_next? && reader.current_char != '"'
          if reader.current_char == '\\' && reader.peek_next_char.in?('"', '\\', '$', '`')
            reader.next_char
          end
          bytes << reader.current_char
          reader.next_char
        end
        reader.next_char if reader.has_next?
      when '$'
        if reader.has_next? && reader.current_char == '\''
          reader.next_char
          reader = ansi_c(reader, bytes)
        else
          bytes << c
        end
      else
        bytes << c
      end
    end
    String.new(bytes.to_slice)
  end

  # Reads an ANSI-C quoted string up to its closing quote into *bytes*;
  # returns the reader past it (`Char::Reader` is a struct).
  private def ansi_c(reader : Char::Reader, bytes : IO::Memory) : Char::Reader
    while reader.has_next?
      c = reader.current_char
      reader.next_char
      return reader if c == '\''
      unless c == '\\' && reader.has_next?
        bytes << c
        next
      end
      e = reader.current_char
      reader.next_char
      case e
      when 'a'      then bytes.write_byte(7)
      when 'b'      then bytes.write_byte(8)
      when 'e', 'E' then bytes.write_byte(27)
      when 'f'      then bytes.write_byte(12)
      when 'n'      then bytes.write_byte(10)
      when 'r'      then bytes.write_byte(13)
      when 't'      then bytes.write_byte(9)
      when 'v'      then bytes.write_byte(11)
      when 'c'
        if reader.has_next?
          bytes.write_byte(reader.current_char.ord.to_u8! & 0x1f)
          reader.next_char
        end
      when '0'..'7'
        n, reader = digits(reader, e.to_i, 8, 2)
        bytes.write_byte(n.to_u8!)
      when 'x'
        n, reader = digits(reader, 0, 16, 2)
        bytes.write_byte(n.to_u8!)
      when 'u', 'U'
        n, reader = digits(reader, 0, 16, e == 'u' ? 4 : 8)
        bytes << (n.in?(0..0x10ffff) && !n.in?(0xd800..0xdfff) ? n.unsafe_chr : Char::REPLACEMENT)
      else
        bytes << e
      end
    end
    reader
  end

  # Reads up to *count* more digits in *base* after *value*; returns the
  # number and the reader past them.
  private def digits(reader : Char::Reader, value : Int32, base : Int32, count : Int32) : {Int32, Char::Reader}
    count.times do
      d = reader.has_next? ? reader.current_char.to_i?(base) : nil
      break unless d
      value = value * base + d
      reader.next_char
    end
    {value, reader}
  end

  # OSC 633 (VS Code): `A`, `B`, `C` and `D;code` as in OSC 133,
  # `E;command line` and `P;Cwd=dir`; values escape `\\` and `\\xHH`.
  private def osc_vscode(arg : String) : Nil
    kind, _, rest = arg.partition(';')
    case kind
    when "A"
      @click_events = 0
      prompt_started
    when "C" then @screen.mark(RowFlags::Output)
    when "D" then command_finished(rest.split(';').first?.try(&.to_i?))
    when "E" then @command_line = vscode_unescape(rest.partition(';')[0])
    when "P"
      key, _, value = rest.partition('=')
      osc_cwd("file://#{URI.encode_path(vscode_unescape(value))}") if key == "Cwd" && !value.empty?
    end
  end

  private def prompt_started : Nil
    @command_line = nil
    @screen.mark(RowFlags::Prompt)
    drop_statuses { |s| !s.state.done? && !s.state.error? }
    prune_resumes
    @events << Event::Prompt.new
  end

  # Where the main screen's cursor was at the last OSC 133 D: the end of
  # the last command's output.
  @output_end : Pin? = nil

  # :nodoc:
  # Returns where the last command's output ended (OSC 133 D) when that
  # is in *list*, for captures.
  def output_end(list : PageList) : Pin?
    @output_end if list.same?(main.list)
  end

  private def command_finished(code : Int32?) : Nil
    @screen.mark_failed if code && code != 0
    list = main.list
    @output_end.try { |pin| list.untrack(pin) }
    ref = list[main.cursor.y]
    @output_end = list.track(Pin.new(ref.page, ref.row, main.cursor.x))
    @events << Event::CommandFinished.new(code, @command_line)
  end

  # Undoes OSC 633's escapes: `\\` and `\\xHH`.
  private def vscode_unescape(text : String) : String
    return text unless text.includes?('\\')
    String.build do |io|
      reader = Char::Reader.new(text)
      while reader.has_next?
        c = reader.current_char
        reader.next_char
        if c == '\\' && reader.current_char == '\\'
          io << '\\'
          reader.next_char
        elsif c == '\\' && reader.current_char == 'x' && (n = text.byte_slice?(reader.pos + 1, 2).try(&.to_u8?(16)))
          io.write_byte(n)
          3.times { reader.next_char }
        else
          io << c
        end
      end
    end.scrub
  end

  # Sends a left click at *col*, *row* (screen cells) to a shell that asked
  # for clicks in its prompt (OSC 133 A `click_events`), when the cursor
  # is at a prompt on the main screen at or above *row*; returns whether
  # it did.
  def click_prompt(col : Int32, row : Int32) : Bool
    return false if @click_events == 0 || !shown_screen.same?(main) || !cursor_visible?
    return false unless 0 <= col < cols && 0 <= row < rows
    list = main.list
    y = main.cursor.y
    while y >= 0
      flags = list[y].flags
      break if flags.output?
      if flags.prompt? || flags.secondary_prompt?
        return false if row < y
        report_y = @click_events == 2 ? row - y : row
        csi_reply { |io| io << "<0;" << col + 1 << ';' << report_y + 1 << 'M' }
        return true
      end
      y -= 1
    end
    false
  end

  # OSC 66: `metadata;text` draws *text* scaled (kitty's text sizing).
  private def osc_text_size(arg : String) : Nil
    meta, _, text = arg.partition(';')
    return if text.empty? || text.bytesize > 4096
    scale = 1
    width = 0
    num = 0
    den = 0
    valign = 0
    halign = 0
    meta.split(':').each do |kv|
      key, _, value = kv.partition('=')
      v = value.to_i? || next
      case key
      when "s" then scale = v.clamp(1, 7)
      when "w" then width = v.clamp(0, 7)
      when "n" then num = v.clamp(0, 15)
      when "d" then den = v.clamp(0, 15)
      when "v" then valign = v.clamp(0, 2)
      when "h" then halign = v.clamp(0, 2)
      end
    end
    num = den = 0 if num >= den
    @screen.print_sized(text, MultiCell.new(scale: scale.to_u8, width: width.to_u8, num: num.to_u8,
      den: den.to_u8, valign: valign.to_u8, halign: halign.to_u8))
  end

  # ---- prompts

  # Scrolls the view to the *delta*-th prompt above (negative) or below
  # (positive) the view's top row; returns whether one was found.
  def scroll_to_prompt(delta : Int32) : Bool
    scroll_to_row(delta, &.prompt?)
  end

  # Scrolls the view to the *delta*-th mark (OSC 1337 SetMark) above
  # (negative) or below (positive) the view's top row; returns whether
  # one was found.
  def scroll_to_mark(delta : Int32) : Bool
    scroll_to_row(delta, &.mark?)
  end

  private def scroll_to_row(delta : Int32, & : RowFlags -> Bool) : Bool
    return false if delta == 0
    list = shown_screen.list
    ref = list.at(view_top)
    step = delta < 0 ? -1 : 1
    left = delta.abs
    while ref = list.offset(ref, step)
      next unless yield ref.flags
      left -= 1
      next unless left == 0
      top = list.index(ref)
      scroll_view(view_top - top)
      return true
    end
    false
  end

  # Returns the text the last command printed: from the last row marked
  # as output (OSC 133 C) up to where the command finished (OSC 133 D),
  # the prompt after it or the cursor; nil without marks.
  def last_command_output : String?
    list = main.list
    ref = list[main.cursor.y]
    start = nil
    while ref
      if ref.flags.output?
        start = ref
        break
      end
      ref = list.offset(ref, -1)
    end
    return nil unless start
    stop = start
    while (nxt = list.offset(stop, 1)) && !nxt.flags.prompt? && list.index(nxt) <= list.active_top + main.cursor.y
      stop = nxt
    end
    col = list.cols - 1
    if (pin = @output_end) && list.index(start) <= (at = list.index(pin.ref)) <= list.index(stop)
      # the command finished on that row, at that column
      if pin.col > 0
        stop, col = pin.ref, pin.col - 1
      elsif at == list.index(start)
        return ""
      else
        stop = list.offset(pin.ref, -1) || stop
      end
    end
    text_between(list, start, 0, stop, col)
  end
end
