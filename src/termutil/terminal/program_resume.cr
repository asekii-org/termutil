require "crypto/subtle"

module TermUtil
  class Terminal
    # How to bring a program back after the terminal restarts (OSC 7577
    # Program Resume).
    #
    # *argv* is the command the program reported; its first element is a
    # bare command name or an absolute path. It is only trusted through
    # `ResumeRules`, which rebuilds the command to run. *cwd* is the
    # directory the program reported, *owner_dir* the one it had when the
    # report came. *first* is true when the owner was the first process on
    # the terminal; else the program ran from that process (a shell).
    # *launch* is the command line the owner was started with and *parent*
    # the name of the process that started it (`ResumeRules.process_name`
    # of its command line, else its `comm`), nil when unknown. *tried* is
    # true once the record was used to start the program again. *start* is
    # the owner's start time (`/proc/<pid>/stat`, clock ticks since boot;
    # 0 without `/proc`): a later process with the same pid has another.
    # *path* is the owner's original `PATH`, which a bare program name is
    # looked up in; nil when unknown.
    record ProgramResume, pid : Int32, time : Int64, argv : Array(String), cwd : String? = nil,
      owner_dir : String? = nil, first : Bool = false, start : UInt64? = nil,
      launch : Array(String)? = nil, parent : String? = nil, tried : Bool = false,
      path : String? = nil do
      # Returns the directory to resume in: *cwd*, else *owner_dir*.
      def directory : String?
        cwd || owner_dir
      end

      # Returns false when the program reported a *cwd* that no longer
      # exists; such a record must not be resumed.
      def resumable? : Bool
        cwd.nil? || Dir.exists?(cwd.not_nil!)
      end
    end

    # Why a resume record changed (`Event::ResumeChanged`).
    enum ResumeReason
      # The program reported a new record.
      Report
      # The program cleared its record (`clear=1`).
      Clear
      # A report was refused, removing the owner's record.
      Rejected
      # The owner process is gone.
      OwnerExited
    end
  end
end

class TermUtil::Terminal
  private RESUME_SEQUENCE = 4096
  private RESUME_ARGS     =  256
  private RESUME_WINDOW   =   60
  private RESUME_KEYS     = {"pid", "time", "argv", "cwd", "clear", "need", "mac"}

  # Records by owner pid.
  @resumes = {} of Int32 => ProgramResume
  # Time of the last accepted report per pid.
  @resume_times = {} of Int32 => Int64
  # When the owner was first seen gone, per pid.
  @resume_gone = {} of Int32 => Time::Instant
  @resume_token : String? = nil

  # How long a record outlives its owner, so the programs of a terminal
  # that is shutting down keep theirs.
  property resume_grace : Time::Span = 2.seconds

  # The rules deciding which records are trusted; nil until a
  # configuration load completed, when nothing is.
  property resume_rules : ResumeRules? = nil

  # :nodoc:
  # Process id of the terminal's first process, set by whoever spawns it;
  # reports from processes outside its tree are rejected, and its own
  # records are resumed as the first process.
  property resume_leader : Int32? = nil

  # Returns the token programs prove themselves with: put it in the
  # environment of the terminal's first process as `OSC7577_TOKEN`, and
  # nowhere else. Nil unless `Options#resume` is set.
  def resume_token : String?
    return unless @options.resume
    @resume_token ||= Random::Secure.urlsafe_base64(16)
  end

  # :nodoc:
  # Takes over the token and records of a terminal in an earlier process
  # image whose programs this one adopted (`PTY.adopt`).
  def take_over_resumes(token : String?, records : Array(ProgramResume)) : Nil
    @resume_token = token if token
    records.each { |r| @resumes[r.pid] = r }
  end

  # Returns the resume records of owners still running.
  #
  # Read them before the terminal's processes are closed, as owners are
  # checked against the running processes.
  def program_resumes : Array(ProgramResume)
    prune_resumes
    @resumes.values
  end

  # Returns the record to start the terminal's program again from, nil
  # for none: of several, the newest of those whose owner no other
  # record's owner started.
  def program_resume : ProgramResume?
    records = program_resumes
    return records.first? if records.size < 2
    pids = records.map(&.pid).to_set
    records.reject { |r| started_by?(r.pid, pids) }.max_by?(&.time) || records.max_by(&.time)
  end

  # Returns whether *record* may start its program again, and the command
  # to run, rebuilt from `#resume_rules`.
  #
  # The command's program is an absolute path: the one the program
  # reported, else its name looked up in the record's `PATH` (else this
  # process's). It is refused as `UntrustedReason::ProgramNotFound` when
  # no executable file is there, and as `UntrustedReason::ProgramInDir`
  # when it lies in the record's directory.
  def resume_verdict(record : ProgramResume) : ResumeVerdict
    refused = resume_refused(record.tried)
    return refused if refused
    verdict = @resume_rules.not_nil!.check(record)
    return verdict unless verdict.trusted?
    return ResumeVerdict.new(nil, verdict.rule, UntrustedReason::DirMissing) unless record.resumable?
    resolve_program(verdict, record)
  end

  # Returns whether the foreground command line *argv*, run in *dir*,
  # matches a `detect` rule of `#resume_rules`, and the command to run.
  def detect_verdict(argv : Array(String), dir : String?) : ResumeVerdict
    refused = resume_refused(false)
    return refused if refused
    @resume_rules.not_nil!.detect(argv, dir)
  end

  # Returns *verdict* with its program replaced by the executable that
  # runs it, or refused.
  private def resolve_program(verdict : ResumeVerdict, record : ProgramResume) : ResumeVerdict
    argv = verdict.argv.not_nil!
    name = argv.first
    reported = record.argv.first
    exe = if name.starts_with?('/')
            name if executable_file?(name)
          elsif reported.starts_with?('/') && program_file?(reported, name)
            reported if executable_file?(reported)
          else
            look_up(name, record.path || ENV["PATH"]?)
          end
    return ResumeVerdict.new(nil, verdict.rule, UntrustedReason::ProgramNotFound) unless exe
    if (dir = record.directory) && in_dir?(exe, dir)
      return ResumeVerdict.new(nil, verdict.rule, UntrustedReason::ProgramInDir)
    end
    ResumeVerdict.new([exe] + argv[1..], verdict.rule)
  end

  # Returns whether the file *path* is the program *name*, with or
  # without an extension.
  private def program_file?(path : String, name : String) : Bool
    base = File.basename(path)
    base == name || File.basename(base, File.extname(base)) == name
  end

  # Returns the first executable *name* in the absolute directories of
  # *path*, nil for none.
  private def look_up(name : String, path : String?) : String?
    return if name.includes?('/')
    path.try &.split(':').each do |dir|
      next unless dir.starts_with?('/')
      file = File.join(dir, name)
      return file if executable_file?(file)
    end
    nil
  end

  private def executable_file?(path : String) : Bool
    File.file?(path) && File::Info.executable?(path)
  end

  # Returns whether the executable *exe* lies directly in *dir*, a
  # directory a program could have planted it in.
  private def in_dir?(exe : String, dir : String) : Bool
    real = File.realpath(dir) rescue dir
    {exe, (File.realpath(exe) rescue exe)}.any? { |e| File.dirname(e).in?(dir, real) }
  end

  # Returns whether a process in *pids* is an ancestor of *pid*.
  private def started_by?(pid : Int32, pids : Set(Int32)) : Bool
    up = pid
    64.times do
      up = proc_stat(up).try(&.[0]) || return false
      return false if up <= 1
      return true if pids.includes?(up)
    end
    false
  end

  private def resume_refused(tried : Bool) : ResumeVerdict?
    reason = if tried
               UntrustedReason::AlreadyTried
             elsif LibC.getuid == 0
               UntrustedReason::Root
             elsif @resume_rules.nil?
               UntrustedReason::ConfigIncomplete
             end
    ResumeVerdict.new(nil, reason: reason) if reason
  end

  # OSC 7577: `key=value` pairs joined by `:`, ending in `:mac=<sha256>`.
  private def osc_program_resume(arg : String) : Nil
    token = resume_token || return
    return if arg.bytesize > RESUME_SEQUENCE
    at = arg.rindex(":mac=") || return
    mac = arg[at + 5..]
    return unless mac.size == 64 && mac.each_char.all? { |c| c.ascii_number? || 'a' <= c <= 'f' }
    body = arg[0, at]
    sum = SHA256.digest("#{body}:#{token}".to_slice).hexstring
    return unless Crypto::Subtle.constant_time_compare(sum, mac)

    pairs = body.split(':').map(&.partition('='))
    time = pairs.find { |pr| pr[0] == "time" }.try { |pr| positive?(pr[2]) ? pr[2].to_i64? : nil } || return
    return unless (Time.utc.to_unix - time).abs <= RESUME_WINDOW
    pid = pairs.find { |pr| pr[0] == "pid" }.try { |pr| positive?(pr[2]) ? pr[2].to_i? : nil }
    return if pid && (last = @resume_times[pid]?) && time < last

    record = parse_resume(pairs, pid, time)
    return reject_resume(pid) unless record
    @resume_times[record.pid] = time
    if record.argv.empty?
      remove_resume(record.pid, ResumeReason::Clear)
    else
      @resumes[record.pid] = record
      @events << Event::ResumeChanged.new(record.pid, record.directory, ResumeReason::Report)
    end
  end

  # Returns the record a report asks for, one with no *argv* for `clear`;
  # nil when the report must be rejected.
  private def parse_resume(pairs : Array({String, String, String}), pid : Int32?, time : Int64) : ProgramResume?
    pid || return
    seen = Set(String).new
    argv = cwd = clear = nil
    pairs.each do |(key, eq, value)|
      return if eq.empty? || key.empty? || !key.each_char.all?(&.ascii_lowercase?)
      return unless seen.add?(key)
      return unless value.each_char.all? { |c| c.ascii_alphanumeric? || c.in?('_', '.', ',', '+', '/', '=', '-') }
      case key
      when "argv"  then argv = value
      when "cwd"   then cwd = value
      when "clear" then clear = value
      when "need"  then return unless value.split(',').all?(&.in?(RESUME_KEYS))
      end
    end
    return if argv.nil? == clear.nil?
    if clear
      return unless clear == "1"
      return ProgramResume.new(pid, time, [] of String)
    end
    args = argv.not_nil!.split(',')
    return if args.size > RESUME_ARGS
    args = args.map { |a| a.empty? ? a : (decode_base64(a) || return) }
    first = args.first
    return if first.empty? || first.starts_with?('-') || (first.includes?('/') && !first.starts_with?('/'))
    if cwd
      cwd = decode_base64(cwd) || return
      return unless cwd.starts_with?('/')
    end
    start = resume_owner?(pid) || return
    parent = proc_stat(pid).try { |(ppid, _, _)| parent_name(ppid) }
    ProgramResume.new(pid, time, args, cwd, owner_dir(pid), pid == @resume_leader, start,
      PTY.process_argv(pid), parent, path: owner_path(pid))
  end

  # Returns the name *pid* goes by (`ResumeRules.process_name`), else its
  # `comm`: node names its main thread `MainThread`, so a script it runs is
  # known by its command line only.
  private def parent_name(pid : Int32) : String?
    PTY.process_argv(pid).try { |argv| ResumeRules.process_name(argv) } ||
      (File.read("/proc/#{pid}/comm").chomp rescue nil)
  end

  private def positive?(value : String) : Bool
    !value.empty? && value[0] != '0' && value.each_char.all?(&.ascii_number?)
  end

  # Returns the start time of *pid* when it runs as this user in the tree
  # of `#resume_leader`, on the leader's controlling terminal; 0 when
  # processes cannot be looked up; nil when the report must be rejected.
  private def resume_owner?(pid : Int32) : UInt64?
    return 0_u64 unless Dir.exists?("/proc/self")
    _, start, tty = proc_stat(pid) || return
    return unless File.info("/proc/#{pid}").owner_id == LibC.getuid.to_s
    leader = @resume_leader || return start
    return unless proc_stat(leader).try(&.[2]) == tty
    up = pid
    64.times do
      return start if up == leader
      return if up <= 1
      up = proc_stat(up).try(&.[0]) || return
    end
    nil
  rescue File::Error
    nil
  end

  # Returns the parent pid, start time and controlling terminal of *pid*
  # (`/proc/<pid>/stat`).
  private def proc_stat(pid : Int32) : {Int32, UInt64, Int32}?
    stat = File.read("/proc/#{pid}/stat")
    fields = stat[(stat.rindex(')') || return) + 2..].split(' ')
    ppid = fields[1]?.try(&.to_i?) || return
    tty = fields[4]?.try(&.to_i?) || return
    start = fields[19]?.try(&.to_u64?) || return
    {ppid, start, tty}
  rescue File::Error
    nil
  end

  # Returns the `PATH` *pid* was started with.
  private def owner_path(pid : Int32) : String?
    File.read("/proc/#{pid}/environ").split('\0').each do |pair|
      return pair[5..] if pair.starts_with?("PATH=")
    end
    nil
  rescue File::Error
    nil
  end

  private def owner_dir(pid : Int32) : String?
    File.readlink("/proc/#{pid}/cwd")
  rescue File::Error
    nil
  end

  # A report passed the mac and time checks but is refused: the command it
  # stood for changed, so the owner's record goes.
  private def reject_resume(pid : Int32?) : Nil
    remove_resume(pid, ResumeReason::Rejected) if pid
  end

  private def remove_resume(pid : Int32, reason : ResumeReason) : Nil
    @resume_gone.delete(pid)
    record = @resumes.delete(pid) || return
    @events << Event::ResumeChanged.new(pid, record.directory, reason)
  end

  # Removes the records whose owner is gone, or is another process with
  # the same pid, for longer than `#resume_grace`.
  private def prune_resumes : Nil
    return if @resumes.empty? || !Dir.exists?("/proc/self")
    now = Time.instant
    @resumes.reject! do |pid, record|
      if proc_stat(pid).try(&.[1]) == record.start
        @resume_gone.delete(pid)
        next false
      end
      gone = @resume_gone.put_if_absent(pid, now)
      next false if now - gone < @resume_grace
      @resume_gone.delete(pid)
      @events << Event::ResumeChanged.new(pid, record.directory, ResumeReason::OwnerExited)
      true
    end
  end
end
