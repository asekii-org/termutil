require "c/pwd"

module TermUtil
  # :nodoc:
  @[::Link("util")]
  lib LibPTY
    TIOCSCTTY   = 0x540E_u64
    TIOCSWINSZ  = 0x5414_u64
    SIG_SETMASK =          2
    WNOHANG     =          1

    struct Winsize
      ws_row : UInt16
      ws_col : UInt16
      ws_xpixel : UInt16
      ws_ypixel : UInt16
    end

    fun openpty(amaster : Int32*, aslave : Int32*, name : UInt8*, termp : Void*, winp : Winsize*) : Int32
    fun setsid : Int32
    fun ioctl(fd : Int32, request : UInt64, ...) : Int32
    fun sigprocmask(how : Int32, set : LibC::SigsetT*, oldset : LibC::SigsetT*) : Int32
    fun getpwuid(uid : UInt32) : LibC::Passwd*
    fun execvpe(file : UInt8*, argv : UInt8**, envp : UInt8**) : Int32
    fun tcgetpgrp(fd : Int32) : Int32
  end

  # A program on a pseudo-terminal: what it writes comes from `#read`, what
  # it reads goes in with `#write`. Installs no signal handlers: reap the
  # program with `#wait`.
  #
  # ```
  # pty = TermUtil::PTY.new
  # pty.spawn(["ls", "-l"], cols: 80, rows: 24)
  # buf = Bytes.new(4096)
  # while (n = pty.read(buf)) > 0
  #   term.feed(buf[0, n])
  # end
  # pty.wait
  # ```
  class PTY
    # Variables of the parent's environment that describe another terminal
    # or carry its secrets.
    private UNSET = {"COLUMNS", "LINES", "TERMCAP", "COLORTERM", "TERM_FEATURES", "TERM_SESSION_ID",
                     "VTE_VERSION", "WT_SESSION", "WT_PROFILE_ID", "TMUX", "TMUX_PANE", "OSC7577_TOKEN"}

    # Prefixes of the variables other terminals set.
    private UNSET_PREFIXES = {"TERM_PROGRAM", "KITTY_", "WEZTERM_", "GHOSTTY_", "ALACRITTY_", "KONSOLE_",
                              "ITERM_", "LC_TERMINAL", "TERMINATOR_", "TILIX_", "FOOT_", "CONTOUR_"}

    # Returns the descriptor of the line, -1 before `#spawn` and after `#close`.
    getter fd = -1
    # Returns the process id of the program, nil before `#spawn` and once reaped.
    getter pid : Int32? = nil
    @queue = IO::Memory.new

    # Returns *shell* when given, else `SHELL`, else the passwd entry's
    # shell, else `/bin/sh`.
    def self.user_shell(shell : String? = nil) : String
      shell.presence || ENV["SHELL"]?.presence || begin
        pw = LibPTY.getpwuid(LibC.getuid)
        sh = pw.null? ? "" : String.new(pw.value.pw_shell)
        sh.empty? ? "/bin/sh" : sh
      end
    end

    # Starts *argv* (nil: the user's shell) on a new line of *cols* x
    # *rows* cells, in *dir*, with *env* added to the environment and
    # `TERM` set to *term*. The program gets `COLORTERM=truecolor`,
    # `TERM_PROGRAM` and `TERM_PROGRAM_VERSION` (`Terminal.program_name`,
    # `Terminal.program_version`), and none of the variables other
    # terminals set (`KITTY_*`, `WEZTERM_*`, `WT_SESSION`, `LC_TERMINAL`,
    # `TERM_FEATURES` and the like); *env* may set them.
    #
    # Raises `IO::Error` when the line cannot be opened or the process not
    # started. A program that cannot be executed exits with 127.
    def spawn(argv : Array(String)? = nil, *, cols : Int32 = 80, rows : Int32 = 24, dir : String? = nil,
              env : Hash(String, String)? = nil, term : String = "xterm-256color") : self
      raise IO::Error.new("already spawned") if @fd >= 0
      list = argv || [PTY.user_shell]
      raise ArgumentError.new("empty command") if list.empty?
      vars = ENV.to_h
      vars.reject! { |k, _| UNSET.includes?(k) || UNSET_PREFIXES.any? { |pre| k.starts_with?(pre) } }
      vars["TERM"] = term
      vars["COLORTERM"] = "truecolor"
      vars["TERM_PROGRAM"] = Terminal.program_name
      vars["TERM_PROGRAM_VERSION"] = Terminal.program_version
      vars.merge!(env) if env
      path = Process.find_executable(list[0], vars["PATH"]?, dir || Dir.current) || list[0]

      # Everything the child uses is made before the fork: it must not allocate.
      argp = list.map(&.to_unsafe) << Pointer(UInt8).null
      entries = vars.map { |k, v| "#{k}=#{v}" }
      envp = entries.map(&.to_unsafe) << Pointer(UInt8).null
      cpath = path.to_unsafe
      cdir = dir.try(&.to_unsafe) || Pointer(UInt8).null
      size = LibPTY::Winsize.new(ws_row: rows.to_u16!, ws_col: cols.to_u16!)

      m = 0
      s = 0
      raise IO::Error.from_errno("openpty") if LibPTY.openpty(pointerof(m), pointerof(s), nil, nil, pointerof(size)) < 0

      all = uninitialized LibC::SigsetT
      old = uninitialized LibC::SigsetT
      LibC.sigfillset(pointerof(all))
      LibPTY.sigprocmask(LibPTY::SIG_SETMASK, pointerof(all), pointerof(old))
      pid = LibC.fork
      if pid == 0
        {LibC::SIGCHLD, LibC::SIGHUP, LibC::SIGINT, LibC::SIGQUIT, LibC::SIGTERM, LibC::SIGPIPE}.each do |sig|
          LibC.signal(sig, LibC::SIG_DFL)
        end
        empty = uninitialized LibC::SigsetT
        LibC.sigemptyset(pointerof(empty))
        LibPTY.sigprocmask(LibPTY::SIG_SETMASK, pointerof(empty), nil)
        LibPTY.setsid
        LibPTY.ioctl(s, LibPTY::TIOCSCTTY, 0)
        LibC.chdir(cdir) unless cdir.null?
        LibC.dup2(s, 0)
        LibC.dup2(s, 1)
        LibC.dup2(s, 2)
        (3...1024).each { |fd| LibC.close(fd) }
        LibPTY.execvpe(cpath, argp.to_unsafe, envp.to_unsafe)
        LibC._exit(127)
      end
      errno = Errno.value
      LibPTY.sigprocmask(LibPTY::SIG_SETMASK, pointerof(old), nil)
      LibC.close(s)
      if pid < 0
        LibC.close(m)
        Errno.value = errno
        raise IO::Error.from_errno("fork")
      end
      LibC.fcntl(m, LibC::F_SETFD, LibC::FD_CLOEXEC)
      @fd = m
      @pid = pid
      self
    end

    # :nodoc:
    # Returns a PTY for a line another process image opened: the master
    # *fd* it kept across `exec` and its program *pid* (nil: gone), which
    # must be a child of this process. Used to take programs over across
    # an upgrade in place.
    def self.adopt(fd : Int32, pid : Int32?) : PTY
      LibC.fcntl(fd, LibC::F_SETFD, LibC::FD_CLOEXEC)
      new(fd, pid)
    end

    def initialize
    end

    private def initialize(@fd : Int32, @pid : Int32?)
    end

    # :nodoc:
    # Lets the line's descriptor survive `exec` (clears `FD_CLOEXEC`), or
    # no longer without *keep*, and returns it, -1 when closed; the next
    # process image takes it over with `.adopt`.
    def keep_across_exec(keep : Bool = true) : Int32
      LibC.fcntl(@fd, LibC::F_SETFD, keep ? 0 : LibC::FD_CLOEXEC) if @fd >= 0
      @fd
    end

    # Reads what the program wrote into *buf*; returns the bytes read, 0
    # once the line closed. Blocks: wait for the descriptor first.
    def read(buf : Bytes) : Int32
      return 0 if @fd < 0
      loop do
        n = LibC.read(@fd, buf.to_unsafe, buf.size)
        return n.to_i32 if n >= 0
        next if Errno.value == Errno::EINTR
        return 0 if Errno.value == Errno::EIO
        raise IO::Error.from_errno("read from PTY")
      end
    end

    # Writes *data* for the program without blocking; what the line does
    # not take now waits for `#flush`.
    def write(data : Bytes) : Nil
      return if @fd < 0 || data.empty?
      unless @queue.empty?
        @queue.write(data)
        return
      end
      n = write_some(data)
      @queue.write(data[n..]) if n < data.size
    end

    # Sends the signal key *byte* stands for (the line's interrupt, quit or
    # suspend character) to the program's foreground process group when the
    # line has signals on; returns whether it did. Pass it to
    # `Terminal#on_signal_key` for mode 19997.
    def signal_for_key(byte : UInt8) : Bool
      return false if @fd < 0
      return false if LibC.tcgetattr(@fd, out t) != 0
      return false if t.c_lflag & LibC::ISIG == 0
      sig = case byte
            when t.c_cc[LibC::VINTR] then Signal::INT
            when t.c_cc[LibC::VQUIT] then Signal::QUIT
            when t.c_cc[LibC::VSUSP] then Signal::TSTP
            else                          return false
            end
      pgrp = LibPTY.tcgetpgrp(@fd)
      pgrp > 0 && LibC.kill(-pgrp, sig.value) == 0
    end

    # Returns the id of the line's foreground process group, the job that
    # reads the keyboard; nil without a line or when the kernel does not
    # tell.
    def foreground_pid : Int32?
      return nil if @fd < 0
      pgrp = LibPTY.tcgetpgrp(@fd)
      pgrp > 0 ? pgrp : nil
    end

    # Returns the command line of the foreground process (see
    # `#foreground_pid`); nil when it is unknown or unreadable.
    def foreground_argv : Array(String)?
      pid = foreground_pid || return nil
      PTY.process_argv(pid)
    end

    # Returns the working directory of the foreground process (see
    # `#foreground_pid`); nil when it is unknown or unreadable.
    def foreground_cwd : String?
      pid = foreground_pid || return nil
      PTY.process_cwd(pid)
    end

    # Returns the command line of process *pid*; nil when it is gone,
    # unreadable (another user's) or a kernel thread.
    def self.process_argv(pid : Int32) : Array(String)?
      data = File.read("/proc/#{pid}/cmdline")
      return nil if data.empty?
      data = data.rchop('\0')
      data.split('\0')
    rescue File::Error | IO::Error
      nil
    end

    # Returns the working directory of process *pid*; nil when it is gone
    # or unreadable.
    def self.process_cwd(pid : Int32) : String?
      File.readlink("/proc/#{pid}/cwd")
    rescue File::Error | IO::Error
      nil
    end

    # Returns whether written data still waits for the line.
    def write_pending? : Bool
      !@queue.empty?
    end

    # Writes waiting data as far as the line takes it; returns whether all
    # of it went.
    def flush : Bool
      return true if @queue.empty?
      data = @queue.to_slice
      n = write_some(data)
      rest = data[n..].dup
      @queue.clear
      @queue.write(rest)
      @queue.empty?
    end

    private def write_some(data : Bytes) : Int32
      flags = LibC.fcntl(@fd, LibC::F_GETFL)
      LibC.fcntl(@fd, LibC::F_SETFL, flags | LibC::O_NONBLOCK)
      n = 0
      begin
        while n < data.size
          r = LibC.write(@fd, data.to_unsafe + n, data.size - n)
          if r < 0
            break if Errno.value == Errno::EAGAIN
            next if Errno.value == Errno::EINTR
            # Nobody reads the other side: drop it.
            return data.size if Errno.value == Errno::EIO
            raise IO::Error.from_errno("write to PTY")
          end
          n += r
        end
      ensure
        LibC.fcntl(@fd, LibC::F_SETFL, flags)
      end
      n
    end

    # Tells the program its size in cells and pixels.
    def resize(cols : Int32, rows : Int32, width : Int32 = 0, height : Int32 = 0) : Nil
      return if @fd < 0
      size = LibPTY::Winsize.new(ws_row: rows.to_u16!, ws_col: cols.to_u16!, ws_xpixel: width.to_u16!,
        ws_ypixel: height.to_u16!)
      LibPTY.ioctl(@fd, LibPTY::TIOCSWINSZ, pointerof(size))
    end

    # Reaps the program; without *blocking*, nil while it runs. Nil also
    # when there is none.
    def wait(blocking : Bool = true) : Process::Status?
      pid = @pid || return nil
      stat = 0
      loop do
        r = LibC.waitpid(pid, pointerof(stat), blocking ? 0 : LibPTY::WNOHANG)
        next if r < 0 && Errno.value == Errno::EINTR
        return reaped(pid, blocking) if r < 0 && Errno.value == Errno::ECHILD
        return nil if r <= 0
        @pid = nil
        return Process::Status.new(system_exit_status: stat)
      end
    end

    # The status of *pid* when Crystal's own SIGCHLD handler reaped it
    # first, which happens once the program runs any `Process`.
    private def reaped(pid : Int32, blocking : Bool) : Process::Status?
      channel = Crystal::System::SignalChildHandler.wait(pid)
      code = if blocking
               channel.receive
             else
               select
               when c = channel.receive then c
               else
                 return nil
               end
             end
      @pid = nil
      Process::Status.new(system_exit_status: code)
    end

    # Closes the line; the kernel sends the program SIGHUP.
    def close : Nil
      return if @fd < 0
      LibC.close(@fd)
      @fd = -1
      @queue.clear
    end
  end
end
