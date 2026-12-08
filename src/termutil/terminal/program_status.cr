require "uri"

module TermUtil
  class Terminal
    # A program's report of what it is doing (OSC 7501 Program Status).
    #
    # *id* is `""` for the program's root record, else a `/`-separated path
    # such as `"build/test"`. *kind* is set only when *state* is `Blocked`,
    # *progress* (0-100) only when it is `Working` or `Blocked`. *app* is the
    # value the report carried; `Terminal#program_app` resolves the inherited one.
    record ProgramStatus, id : String, state : State, kind : Kind? = nil, progress : Int32? = nil,
      app : String? = nil, title : String? = nil, message : String? = nil do
      enum State
        Idle
        Working
        Done
        Blocked
        Error
      end

      enum Kind
        Permission
        Question
        Auth
      end

      # Returns true for `Working` and `Blocked`, the states a program's exit
      # or the next prompt removes.
      def active? : Bool
        state.working? || state.blocked?
      end
    end
  end
end

class TermUtil::Terminal
  private STATUS_RECORDS  =  256
  private STATUS_SEQUENCE = 4096
  private STATUS_QUERY    = "7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth"

  # Records by id, least recently updated first.
  @statuses = {} of String => ProgramStatus
  # Set by the first OSC 7501; OSC 9;4 stops mapping to the root record until RIS.
  @status_reported = false

  # Returns the status records, least recently updated first.
  def program_statuses : Array(ProgramStatus)
    @statuses.values
  end

  # Returns the status record *id*, `""` for the root one.
  def program_status(id : String = "") : ProgramStatus?
    @statuses[id]?
  end

  # Returns the app of record *id*: its own, else the nearest ancestor's.
  def program_app(id : String = "") : String?
    loop do
      @statuses[id]?.try(&.app).try { |app| return app }
      return nil if id.empty?
      id = id.rpartition('/')[0]
    end
  end

  # Removes the `Done` and `Error` records, for when the user has seen them
  # (the pane got focus, say).
  def dismiss_program_statuses : Nil
    drop_statuses { |s| s.state.done? || s.state.error? }
  end

  # Tells the terminal its program exited with *status* (nil when unknown):
  # removes the `Working`, `Blocked` and `Idle` records and the resume
  # records of owners that are gone, and sends `Event::ChildExited`.
  def program_exited(status : Process::Status? = nil) : Nil
    drop_statuses { |s| !s.state.done? && !s.state.error? }
    prune_resumes
    @events << Event::ChildExited.new(status)
  end

  # OSC 7501: `key=value` pairs joined by `:`, or `?`.
  private def osc_program_status(arg : String, bell : Bool) : Nil
    return osc_reply(bell, &.<<(STATUS_QUERY)) if arg == "?"
    return if arg.bytesize > STATUS_SEQUENCE
    state = id = kind = progress = app = title = message = nil
    arg.split(':') do |pair|
      key, eq, value = pair.partition('=')
      key = key.strip
      value = value.strip
      next if eq.empty? || key.empty? || key.size > 16 || !key.each_char.all?(&.ascii_lowercase?)
      case key
      when "title" then title = value
      when "msg"   then message = value
      else
        next unless value.each_char.all? { |c| c.ascii_alphanumeric? || c.in?('_', '.', ',', '+', '/', '=', '-') }
        case key
        when "state"    then state = value
        when "id"       then id = value
        when "kind"     then kind = value
        when "progress" then progress = value
        when "app"      then app = value
        end
      end
    end
    return unless state
    return if id && !status_id?(id)
    id ||= ""
    @status_reported = true
    return clear_statuses(id) if state == "clear"
    st = ProgramStatus::State.parse?(state) || return
    return unless state.each_char.all?(&.ascii_lowercase?)
    title = title.try { |t| decode_text(t, 256, 192) || return }
    message = message.try { |m| decode_text(m, 2732, 2048) || return }
    blocked = st.blocked?
    kind = blocked ? kind.try { |k| ProgramStatus::Kind.parse?(k) if k.each_char.all?(&.ascii_lowercase?) } : nil
    progress = progress.try { |p| p.to_i?(whitespace: false) if p.each_char.all?(&.ascii_number?) }
    progress = nil unless (blocked || st.working?) && progress.try(&.in?(0..100))
    app = nil unless app.try { |a| name_part?(a) }
    put_status ProgramStatus.new(id, st, kind, progress, app, title, message)
  end

  # Returns true when *id* is 1-8 segments of `[A-Za-z0-9_.+-]{1,32}` joined
  # by `/`, 263 bytes at most (what those limits allow, as in kitty).
  private def status_id?(id : String) : Bool
    return false if id.bytesize > 263
    parts = id.split('/')
    parts.size <= 8 && parts.all? { |part| name_part?(part) }
  end

  private def name_part?(s : String) : Bool
    1 <= s.size <= 32 && s.each_char.all? { |c| c.ascii_alphanumeric? || c.in?('_', '.', '+', '-') }
  end

  # Decodes base64 *value* into one line of UTF-8 text; nil when it does not
  # decode, holds control characters or goes over *limit* (encoded) or
  # *decoded* bytes.
  private def decode_text(value : String, limit : Int32, decoded : Int32) : String?
    return if value.bytesize > limit
    text = decode_base64(value) || return
    text if text.bytesize <= decoded
  end

  # Decodes standard base64 with optional padding into clean UTF-8 text.
  private def decode_base64(value : String) : String?
    pad = value.index('=')
    return if pad && (value.size % 4 != 0 || value.size - pad > 2 || value[pad..].count('=') != value.size - pad)
    return unless value.each_char.all? { |c| c.ascii_alphanumeric? || c.in?('+', '/', '=') }
    text = String.new(Base64.decode(value))
    text if text.valid_encoding? && text.each_char.none? { |c| c.ord < 0x20 || 0x7f <= c.ord <= 0x9f }
  rescue Base64::Error
    nil
  end

  private def put_status(status : ProgramStatus) : Nil
    @statuses.delete(status.id)
    @statuses[status.id] = status
    @events << Event::StatusChanged.new(status.id, status)
    return if @statuses.size <= STATUS_RECORDS
    oldest = @statuses.first_key
    @statuses.delete(oldest)
    @events << Event::StatusChanged.new(oldest, nil)
  end

  # Removes record *id* and its subtree; every record for the root id `""`.
  private def clear_statuses(id : String) : Nil
    prefix = "#{id}/"
    drop_statuses { |s| id.empty? || s.id == id || s.id.starts_with?(prefix) }
  end

  private def drop_statuses(& : ProgramStatus -> Bool) : Nil
    @statuses.reject! do |key, status|
      next false unless yield status
      @events << Event::StatusChanged.new(key, nil)
      true
    end
  end

  # RIS: removes every record and maps OSC 9;4 again.
  private def reset_statuses : Nil
    clear_statuses("")
    @status_reported = false
  end

  # OSC 9;9: an absolute path, maybe quoted, reported as a `file://` URI.
  private def conemu_cwd(path : String) : Nil
    path = path[1...-1] if path.size > 1 && path.starts_with?('"') && path.ends_with?('"')
    return unless path.starts_with?('/')
    osc_cwd("file://#{System.hostname}#{URI.encode_path(path)}")
  end

  # OSC 9: a notification (iTerm2), or a ConEmu command such as
  # `4;state;progress` or `9;path` (the working directory).
  private def osc_conemu(arg : String) : Nil
    command, sep, rest = arg.partition(';')
    unless command.each_char.all?(&.ascii_number?) && !command.empty?
      return notify("", arg)
    end
    return conemu_cwd(rest) if command == "9"
    return unless command == "4" && !sep.empty? && !@status_reported
    st, _, pr = rest.partition(';')
    progress = pr.to_i?.try(&.clamp(0, 100))
    case st
    when "0" then clear_statuses("") unless @statuses.empty?
    when "1" then put_status ProgramStatus.new("", :working, progress: progress || 0)
    when "2" then put_status ProgramStatus.new("", :error)
    when "3" then put_status ProgramStatus.new("", :working)
    when "4" then put_status ProgramStatus.new("", :blocked, progress: progress)
    end
  end

  # OSC 777: `notify;title;body` (rxvt-unicode, foot, Ghostty).
  private def osc_notify(arg : String) : Nil
    command, _, rest = arg.partition(';')
    return unless command == "notify"
    title, _, body = rest.partition(';')
    notify(title, body)
  end

  # Title and body gathered from OSC 99 chunks (`d=0`), with their id.
  @notification : {String, String, String}? = nil

  # OSC 99: `metadata;payload`, kitty's desktop notifications. Title and body
  # parts only; chunks with `d=0` gather until the last one.
  private def osc_kitty_notify(arg : String) : Nil
    meta, _, payload = arg.partition(';')
    id = ""
    done = true
    part = "title"
    encoded = false
    meta.split(':') do |pair|
      key, _, value = pair.partition('=')
      case key
      when "i" then id = value
      when "d" then done = value != "0"
      when "p" then part = value
      when "e" then encoded = value == "1"
      end
    end
    return unless part.in?("title", "body")
    text = encoded ? (String.new(Base64.decode(payload)) rescue return) : payload
    pending = @notification
    pending = {id, "", ""} unless pending && pending[0] == id
    title, body = part == "title" ? {pending[1] + text, pending[2]} : {pending[1], pending[2] + text}
    if done || title.bytesize + body.bytesize > 4096
      @notification = nil
      notify(title, body)
    else
      @notification = {id, title, body}
    end
  end

  private def notify(title : String, body : String) : Nil
    @events << Event::Notification.new(title.scrub, body.scrub)
  end
end
