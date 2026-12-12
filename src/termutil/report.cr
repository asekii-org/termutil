require "base64"
require "./terminal/program_status_record"
require "./terminal/sha256"

module TermUtil
  # Builds the reports a program sends to the terminal it runs in: what it
  # is doing (OSC 7501 Program Status) and how to start it again after the
  # terminal restarts (OSC 7577 Program Resume).
  #
  # Write a report to the program's terminal: its own output, or the
  # terminal device of the process it reports for.
  #
  # ```
  # require "termutil/report"
  #
  # STDOUT << TermUtil::Report.status(:working, app: "mytool")
  # if token = TermUtil::Report.token
  #   STDOUT << TermUtil::Report.resume(["mytool", "--session", id], token, cwd: Dir.current)
  # end
  # ```
  module Report
    alias State = Terminal::ProgramStatus::State
    alias Kind = Terminal::ProgramStatus::Kind

    private STATUS_SEQUENCE = 4096
    private RESUME_SEQUENCE = 4096
    private RESUME_ARGS     =  256
    private TITLE_BYTES     =  192
    private MESSAGE_BYTES   = 2048

    # Returns the token resume reports are signed with: `OSC7577_TOKEN` in
    # the environment, nil when the terminal takes no resume reports.
    def self.token : String?
      ENV["OSC7577_TOKEN"]?.presence
    end

    # Returns the report that record *id* (`""` for the program itself,
    # else a path such as `"build/test"`) is in *state*.
    #
    # *kind* says what a `Blocked` program waits for; *progress* (0–100)
    # goes with `Working` and `Blocked`. *app* names the program, *title*
    # and *message* describe the task in one line of text each.
    #
    # Raises `ArgumentError` for a report the terminal would drop: *id* not
    # 1–8 segments of `[A-Za-z0-9_.+-]{1,32}` joined by `/`, *app* not one
    # such segment, *kind* without `Blocked`, *progress* outside 0–100 or
    # without `Working` or `Blocked`, *title* over 192 bytes, *message* over
    # 2048, or either with control characters.
    def self.status(state : State, *, kind : Kind? = nil, progress : Int32? = nil, app : String? = nil,
                    id : String = "", title : String? = nil, message : String? = nil) : String
      raise ArgumentError.new("invalid status id #{id.inspect}") unless id.empty? || id?(id)
      raise ArgumentError.new("invalid app #{app.inspect}") if app && !name?(app)
      raise ArgumentError.new("kind needs the Blocked state") if kind && !state.blocked?
      if progress && !(progress.in?(0..100) && (state.working? || state.blocked?))
        raise ArgumentError.new("progress #{progress} needs 0-100 and the Working or Blocked state")
      end
      report = String.build do |io|
        io << "id=" << id << ':' unless id.empty?
        io << "state=" << state.to_s.downcase
        io << ":kind=" << kind.to_s.downcase if kind
        io << ":progress=" << progress if progress
        io << ":app=" << app if app
        io << ":title=" << text(title, TITLE_BYTES, "title") if title
        io << ":msg=" << text(message, MESSAGE_BYTES, "message") if message
      end
      osc(7501, report, STATUS_SEQUENCE)
    end

    # Returns the report removing status record *id* and the records below
    # it; with `""`, every record of the program.
    #
    # Raises `ArgumentError` for an *id* `.status` refuses.
    def self.clear_status(id : String = "") : String
      raise ArgumentError.new("invalid status id #{id.inspect}") unless id.empty? || id?(id)
      osc(7501, id.empty? ? "state=clear" : "id=#{id}:state=clear", STATUS_SEQUENCE)
    end

    # Returns the report, signed with *token*, that the process *pid* comes
    # back as *argv* in *cwd* after the terminal restarts.
    #
    # The terminal starts it again only when its `Terminal::ResumeRules`
    # trust *argv*, and runs the command the rule rebuilds; *pid* must run
    # in the terminal's process tree. *time* must be within a minute of
    # the terminal's clock.
    #
    # Raises `ArgumentError` when *argv* is empty, has over 256 words or a
    # first word that is empty, starts with `-` or is a relative path, when
    # *cwd* is not absolute, or when the report exceeds 4096 bytes.
    def self.resume(argv : Array(String), token : String, *, pid : Int32 = Process.pid.to_i32,
                    cwd : String? = nil, time : Time = Time.utc) : String
      first = argv.first? || raise ArgumentError.new("empty command")
      raise ArgumentError.new("over #{RESUME_ARGS} words") if argv.size > RESUME_ARGS
      if first.empty? || first.starts_with?('-') || (first.includes?('/') && !first.starts_with?('/'))
        raise ArgumentError.new("invalid program #{first.inspect}")
      end
      raise ArgumentError.new("cwd #{cwd.inspect} is not absolute") if cwd && !cwd.starts_with?('/')
      body = String.build do |io|
        io << "pid=" << pid << ":time=" << time.to_unix << ":argv="
        argv.join(io, ',') { |word, o| Base64.strict_encode(word, o) }
        io << ":cwd=" << Base64.strict_encode(cwd) if cwd
      end
      signed(body, token)
    end

    # Returns the report, signed with *token*, removing the resume record of
    # the process *pid*.
    def self.clear_resume(token : String, *, pid : Int32 = Process.pid.to_i32, time : Time = Time.utc) : String
      signed("pid=#{pid}:time=#{time.to_unix}:clear=1", token)
    end

    # :nodoc:
    # Returns whether *id* is a status record id: 1–8 `.name?` segments
    # joined by `/`, 263 bytes at most (kitty's limits).
    def self.id?(id : String) : Bool
      return false if id.bytesize > 263
      parts = id.split('/')
      parts.size <= 8 && parts.all? { |part| name?(part) }
    end

    # :nodoc:
    # Returns whether *s* is 1–32 of `[A-Za-z0-9_.+-]`.
    def self.name?(s : String) : Bool
      1 <= s.size <= 32 && s.each_char.all? { |c| c.ascii_alphanumeric? || c.in?('_', '.', '+', '-') }
    end

    private def self.text(value : String, limit : Int32, what : String) : String
      raise ArgumentError.new("#{what} over #{limit} bytes") if value.bytesize > limit
      if !value.valid_encoding? || value.each_char.any? { |c| c.ord < 0x20 || 0x7f <= c.ord <= 0x9f }
        raise ArgumentError.new("#{what} holds control characters or invalid UTF-8")
      end
      Base64.strict_encode(value)
    end

    private def self.signed(body : String, token : String) : String
      mac = SHA256.digest("#{body}:#{token}".to_slice).hexstring
      osc(7577, "#{body}:mac=#{mac}", RESUME_SEQUENCE)
    end

    private def self.osc(code : Int32, arg : String, limit : Int32) : String
      raise ArgumentError.new("report over #{limit} bytes") if arg.bytesize > limit
      "\e]#{code};#{arg}\e\\"
    end
  end
end
