require "base64"
require "compress/zlib"
require "crypto/subtle"
require "./sha256"

module TermUtil
  class Terminal
    # Carries out kitty file transfers (OSC 5113) for a terminal whose
    # `Options#file_transfer` is on: programs send files to this machine
    # and read files from it, after the user allowed each transfer.
    #
    # Pass each `Event::FileTransfer` command to `#handle`; the engine
    # answers through the block given to `.new`, whose text goes to
    # `Terminal#file_transfer_reply`. A new transfer calls `#on_request`;
    # answer it with `#answer`. File data for programs that read files
    # waits until `#pump` sends it, so the host can stop while the
    # program's input is full.
    #
    # ```
    # transfer = TermUtil::Terminal::FileTransfer.new { |reply| term.file_transfer_reply(reply) }
    # transfer.on_request { |req| transfer.answer(req.id, ask_user(req.access)) }
    # term.each_event do |ev|
    #   transfer.handle(ev.command) if ev.is_a?(TermUtil::Terminal::Event::FileTransfer)
    # end
    # transfer.pump while transfer.pending?
    # ```
    #
    # Relative paths and paths starting with `~` are taken from the home
    # directory. Delta (rsync) transfers are not supported: files sent here
    # arrive whole, and a program asking for a delta of a file it reads
    # gets `EINVAL` for that file.
    class FileTransfer
      # What a program asks to do with the files of this machine.
      enum Access
        # Write files here (the program sends them; kitty's `send`).
        Write
        # Read files from here (the program receives them; kitty's
        # `receive`).
        Read
      end

      # A program's request to start transfer *id*, which `#answer`
      # allows or refuses.
      record Request, id : String, access : Access

      # Returns the most bytes of file data in one command.
      CHUNK = 4096

      # Returns how long a transfer may stay idle before it is dropped.
      EXPIRY = 10.minutes

      # Returns the most transfers each way at once; more are ignored.
      MAX_SESSIONS = 10

      # Returns the password that lets a program skip the user's
      # confirmation (the protocol's `bypass`, as SHA-256); nil, the
      # default, refuses every transfer that offers one.
      property password : String? = nil

      @request : Proc(Request, Nil)? = nil
      @writes = {} of String => Incoming
      @reads = {} of String => Outgoing

      # Creates an engine that sends its replies to *reply*: the text after
      # `5113;`.
      def initialize(&@reply : String -> Nil)
      end

      # Calls *block* for each new transfer; until a block is given every
      # transfer is refused.
      def on_request(&@request : Request -> Nil) : Nil
      end

      # Returns true while a program waits for file data `#pump` sends.
      def pending? : Bool
        @reads.each_value.any?(&.sending?)
      end

      # Carries out *command*, the text after `5113;`. Commands that do not
      # parse, have no id or name no known transfer are ignored.
      def handle(command : String) : Nil
        return unless (cmd = Command.parse(command)) && !cmd.id.empty?
        prune
        if cmd.action.cancel?
          if s = @writes[cmd.id]? || @reads[cmd.id]?
            drop(s)
            ack(s, Status.new("CANCELED"))
          end
          return
        end
        if s = @writes[cmd.id]?
          write(s, cmd)
        elsif s = @reads[cmd.id]?
          read(s, cmd)
        elsif cmd.action.send?
          start(Incoming.new(cmd), @writes)
        elsif cmd.action.receive?
          start(Outgoing.new(cmd), @reads)
        end
      end

      # Allows or refuses transfer *id*; does nothing when it is not
      # waiting for an answer.
      def answer(id : String, allowed : Bool) : Nil
        s = @writes[id]? || @reads[id]?
        return unless s && !s.accepted?
        unless allowed
          drop(s)
          error(s, Status.new("EPERM", "User refused the transfer"))
          return
        end
        s.accepted = true
        ack(s, Status.new("OK"))
        list(s) if s.is_a?(Outgoing) && s.complete?
      end

      # Sends file data to programs reading files, up to about *limit*
      # bytes of it; returns `#pending?`.
      def pump(limit : Int32 = 1 << 20) : Bool
        sent = 0
        @reads.each_value.select(&.sending?).to_a.each do |s|
          while sent < limit && (cmd = next_chunk(s))
            sent += cmd.data.size
            send(cmd)
          end
        end
        pending?
      end

      # Drops every transfer, closing its files.
      def close : Nil
        @writes.each_value(&.close)
        @reads.each_value(&.close)
        @writes.clear
        @reads.clear
      end

      private def start(s : Session, map) : Nil
        return if map.size >= MAX_SESSIONS
        map[s.id] = s
        if bypass = s.bypass
          answer(s.id, bypassed?(s.id, bypass))
        elsif r = @request
          r.call(Request.new(s.id, s.is_a?(Incoming) ? Access::Write : Access::Read))
        else
          answer(s.id, false)
        end
      end

      private def bypassed?(id : String, bypass : String) : Bool
        return false unless pw = @password
        digest = SHA256.digest("#{id};#{pw}".to_slice).hexstring
        Crypto::Subtle.constant_time_compare(bypass, "sha256:#{digest}")
      end

      # ---- a program writes files here

      private def write(s : Incoming, cmd : Command) : Nil
        return drop(s) if cmd.action.send? || !s.accepted?
        s.touch
        case cmd.action
        when .file?
          f = s.start_file(cmd)
          if f.directory?
            Dir.mkdir_p(f.name)
            ack(s, Status.new("OK", file_id: f.file_id, name: f.name))
          else
            ack(s, Status.new("STARTED", file_id: f.file_id, name: f.name, size: f.existing_size))
          end
        when .data?, .end_data?
          return unless f = s.files[cmd.file_id]?
          return if f.failed?
          before = f.written
          s.add_data(f, cmd.data, cmd.action.end_data?)
          if f.closed?
            ack(s, Status.new("OK", file_id: f.file_id, name: f.name, size: f.written))
          elsif f.written > before
            ack(s, Status.new("PROGRESS", file_id: f.file_id, size: f.written))
          end
        when .finish?
          drop(s)
          s.commit
        else
          drop(s)
        end
      rescue ex : Failure
        error(s, ex.status)
      rescue ex : File::Error | IO::Error | RuntimeError
        error(s, Status.os(ex, "Failed to write the file", cmd.file_id))
      end

      # ---- a program reads files from here

      private def read(s : Outgoing, cmd : Command) : Nil
        return drop(s) if cmd.action.receive?
        s.touch
        case cmd.action
        when .file?
          if s.listed?
            s.queue(cmd)
          else
            s.add_spec(cmd)
            list(s) if s.accepted? && s.complete?
          end
        when .data?, .end_data?
          raise Failure.new("EINVAL", "Delta transfers are not supported", cmd.file_id)
        else
          drop(s)
        end
      rescue ex : Failure
        drop(s)
        error(s, ex.status)
      rescue ex : File::Error | IO::Error | RuntimeError
        drop(s)
        error(s, Status.os(ex, "Failed to read the file", cmd.file_id))
      end

      # Sends the metadata of every file the program asked for, then `OK`
      # with the home directory.
      private def list(s : Outgoing) : Nil
        entries, errors = Listing.new(s.specs).run
        errors.each { |st| error(s, st) }
        if entries.empty?
          drop(s)
          error(s, Status.new("ENOENT", "No files found")) if errors.empty?
          return
        end
        entries.each do |e|
          s.allow(e.name)
          e.id = s.id
          send(e)
        end
        send(Status.new("OK", name: FileTransfer.home).command(s.id))
        s.listed = true
      end

      private def next_chunk(s : Outgoing) : Command?
        cmd = s.next_chunk
        cmd.id = s.id if cmd
        cmd
      rescue ex : File::Error | IO::Error | RuntimeError
        drop(s)
        error(s, Status.os(ex, "Failed to read data from the file", s.active_file_id))
        nil
      end

      # ---- replies and bookkeeping

      private def ack(s : Session, status : Status) : Nil
        send(status.command(s.id)) if s.quiet < 1
      end

      private def error(s : Session, status : Status) : Nil
        send(status.command(s.id)) if s.quiet < 2
      end

      private def send(cmd : Command) : Nil
        @reply.call(cmd.to_s)
      end

      private def drop(s : Session) : Nil
        s.close
        s.is_a?(Incoming) ? @writes.delete(s.id) : @reads.delete(s.id)
      end

      private def prune : Nil
        now = Time.instant
        {@writes, @reads}.each do |map|
          map.reject! do |_, s|
            next false unless now - s.last > EXPIRY
            s.close
            true
          end
        end
      end

      # :nodoc:
      def self.home : String
        ENV["HOME"]? || Path.home.to_s
      end

      # :nodoc:
      #
      # Returns *name* as an absolute, normalized path: `~` is the home
      # directory, and so is the base of relative paths.
      def self.resolve(name : String) : String
        Path[name].expand(home, home: true).to_s
      end

      # ---- the wire format

      # :nodoc:
      enum Action
        Invalid
        Send
        File
        Data
        EndData
        Receive
        Cancel
        Status
        Finish
      end

      # :nodoc:
      enum Kind
        Regular
        Directory
        Symlink
        Link
      end

      # :nodoc:
      #
      # One OSC 5113 command: `key=value` pairs joined by `;`.
      class Command
        private ACTIONS = {"send" => Action::Send, "file" => Action::File, "data" => Action::Data,
                           "end_data" => Action::EndData, "receive" => Action::Receive,
                           "cancel" => Action::Cancel, "status" => Action::Status, "finish" => Action::Finish}
        private KINDS = {"regular" => Kind::Regular, "directory" => Kind::Directory,
                         "symlink" => Kind::Symlink, "link" => Kind::Link}

        property action = Action::Invalid
        property? zlib = false
        property kind = Kind::Regular
        property? rsync = false
        property id = ""
        property file_id = ""
        property bypass = ""
        property quiet = 0
        property mtime = -1_i64
        property permissions = -1_i64
        property size = -1_i64
        property name = ""
        property status = ""
        property parent = ""
        property data = Bytes.empty

        def initialize(@action = Action::Invalid, @id = "", @file_id = "")
        end

        # Returns the command *text* holds; nil when it has no valid action
        # or a value does not decode.
        def self.parse(text : String) : Command?
          c = Command.new
          text.split(';') do |item|
            key, sep, value = item.partition('=')
            next if sep.empty?
            case key
            when "ac"  then c.action = ACTIONS[value]? || return nil
            when "zip" then c.zlib = value == "zlib"
            when "ft"  then c.kind = KINDS[value]? || return nil
            when "tt"  then c.rsync = value == "rsync"
            when "id"  then c.id = safe(value)
            when "fid" then c.file_id = safe(value)
            when "pr"  then c.parent = safe(value)
            when "pw"  then c.bypass = text64(value) || return nil
            when "n"   then c.name = text64(value) || return nil
            when "st"  then c.status = text64(value) || return nil
            when "d"   then c.data = bytes64(value) || return nil
            when "q"   then c.quiet = value.to_i? || return nil
            when "mod" then c.mtime = value.to_i64? || return nil
            when "prm" then c.permissions = value.to_i64? || return nil
            when "sz"  then c.size = value.to_i64? || return nil
            end
          end
          c.action.invalid? ? nil : c
        end

        def to_s(io : IO) : Nil
          fields = [{"ac", ACTIONS.key_for(@action)}] of {String, String}
          fields << {"zip", "zlib"} if @zlib
          fields << {"ft", KINDS.key_for(@kind)} unless @kind.regular?
          fields << {"tt", "rsync"} if @rsync
          fields << {"id", @id} unless @id.empty?
          fields << {"fid", @file_id} unless @file_id.empty?
          fields << {"pw", unpadded(@bypass)} unless @bypass.empty?
          fields << {"q", @quiet.to_s} unless @quiet == 0
          fields << {"mod", @mtime.to_s} unless @mtime == -1
          fields << {"prm", @permissions.to_s} unless @permissions == -1
          fields << {"sz", @size.to_s} unless @size == -1
          fields << {"n", unpadded(@name)} unless @name.empty?
          fields << {"st", unpadded(@status)} unless @status.empty?
          fields << {"pr", @parent} unless @parent.empty?
          fields << {"d", unpadded(@data)} unless @data.empty?
          fields.join(io, ';') { |(k, v), o| o << k << '=' << v }
        end

        # Standard base64 without the padding, as kitty and its kitten
        # write and read it: the kitten rejects `=`.
        private def unpadded(value : String | Bytes) : String
          Base64.strict_encode(value).rstrip('=')
        end

        private def self.safe(value : String) : String
          value.delete { |c| !(c.ascii_alphanumeric? || "_:./@-".includes?(c)) }
        end

        private def self.bytes64(value : String) : Bytes?
          Base64.decode(value)
        rescue Base64::Error
          nil
        end

        private def self.text64(value : String) : String?
          bytes64(value).try { |b| String.new(b).scrub }
        end
      end

      # :nodoc:
      #
      # A status reply: `CODE` or `CODE:message`.
      record Status, code : String, message : String = "", file_id : String = "",
        name : String = "", size : Int64 = -1_i64 do
        # Returns the status of *ex*, named by its errno.
        def self.os(ex : Exception, message : String, file_id : String = "") : Status
          code = ex.as?(RuntimeError).try(&.os_error).try(&.to_s) || "EIO"
          Status.new(code, message, file_id)
        end

        def command(id : String) : Command
          c = Command.new(Action::Status, id, @file_id)
          c.status = @message.empty? ? @code : "#{@code}:#{@message}"
          c.name = @name
          c.size = @size
          c
        end
      end

      # :nodoc:
      class Failure < Exception
        getter status : Status

        def initialize(code : String, message : String, file_id : String = "")
          @status = Status.new(code, message, file_id)
          super(message)
        end
      end

      # :nodoc:
      #
      # What both directions of a transfer keep.
      abstract class Session
        getter id : String
        getter quiet : Int32
        getter bypass : String?
        property? accepted = false
        getter last = Time.instant

        def initialize(cmd : Command)
          @id = cmd.id
          @quiet = cmd.quiet
          @bypass = cmd.bypass.presence
        end

        def touch : Nil
          @last = Time.instant
        end

        abstract def close : Nil
      end

      # ---- files written here

      # :nodoc:
      class Incoming < Session
        getter files = {} of String => DestFile
        # The symlinks this transfer made: nothing is written through them.
        @symlinks = Set(String).new

        def start_file(cmd : Command) : DestFile
          raise Failure.new("EINVAL", "The file_id #{cmd.file_id} already exists", cmd.file_id) if @files.has_key?(cmd.file_id)
          f = @files[cmd.file_id] = DestFile.new(cmd)
          begin
            check_parents(f)
            f.check_destination
          rescue ex
            f.fail
            raise ex
          end
          f
        end

        def add_data(f : DestFile, data : Bytes, last : Bool) : Nil
          check_parents(f) unless f.open?
          f.write(data, last, @files)
          @symlinks << f.name if last && f.kind.symlink?
        rescue ex
          f.fail
          raise ex
        end

        # Applies the metadata of the directories, deepest first.
        def commit : Nil
          @files.each_value.select(&.directory?).to_a.sort_by! { |f| -f.name.size }.each do |f|
            f.apply_metadata
          rescue File::Error | RuntimeError
          end
        end

        def close : Nil
          @files.each_value(&.close)
        end

        # Refuses a path that passes through a symlink this transfer made,
        # which could send it anywhere.
        private def check_parents(f : DestFile) : Nil
          return if @symlinks.empty?
          Path[f.name].parents.each do |p|
            next unless @symlinks.includes?(p.to_s) && FileTransfer.lstat(p.to_s).try(&.symlink?)
            raise Failure.new("EPERM", "Refusing to write #{f.name} through the symlink #{p} this transfer made", f.file_id)
          end
        end
      end

      # :nodoc:
      class DestFile
        getter name : String
        getter file_id : String
        getter kind : Kind
        getter written = 0_i64
        getter? closed : Bool
        getter? failed = false
        @mtime : Int64
        @permissions : Int64
        @existing : Stat?
        @inflater : Inflater?
        @io : IO::FileDescriptor? = nil
        @target = IO::Memory.new

        def initialize(cmd : Command)
          @name = FileTransfer.resolve(cmd.name)
          @file_id = cmd.file_id
          @kind = cmd.kind
          @mtime = cmd.mtime
          @permissions = cmd.permissions == -1 ? -1_i64 : cmd.permissions & 0o7777
          @existing = FileTransfer.lstat(@name)
          @inflater = Inflater.new if cmd.zlib? && @kind.regular?
          @closed = directory?
        end

        def directory? : Bool
          @kind.directory?
        end

        def open? : Bool
          !@io.nil?
        end

        def existing_size : Int64
          @existing.try(&.size) || -1_i64
        end

        def check_destination : Nil
          return if directory? || !(st = @existing)
          is_dir = st.directory?
          # A regular file must not replace a symlink to a directory.
          is_dir ||= st.symlink? && @kind.regular? && File.directory?(@name)
          raise Failure.new("EISDIR", "Cannot replace the existing directory #{@name} with a file", @file_id) if is_dir
        end

        def write(data : Bytes, last : Bool, files : Hash(String, DestFile)) : Nil
          raise Failure.new("EISDIR", "Cannot write data to a directory entry", @file_id) if directory?
          raise Failure.new("EINVAL", "Cannot write to a closed file", @file_id) if @closed
          if @kind.regular?
            io = @io ||= create
            if inf = @inflater
              inf.feed(data) { |chunk| io.write(chunk) }
            else
              io.write(data)
            end
            @written = io.pos.to_i64
            return unless last
            raise Failure.new("EINVAL", "The compressed data ends early", @file_id) if (inf = @inflater) && !inf.done?
            close
            apply_metadata
          else
            @target.write(data)
            @written += data.size
            link(files) if last
          end
        end

        def fail : Nil
          @failed = true
          close
        end

        def close : Nil
          @closed = true
          @io.try &.close
          @io = nil
          @inflater.try &.close
          @inflater = nil
        end

        def apply_metadata(nofollow : Bool = false) : Nil
          File.chmod(@name, @permissions.to_i) if @permissions != -1 && !nofollow
          FileTransfer.set_mtime(@name, @mtime, nofollow) if @mtime != -1
        end

        private def create : IO::FileDescriptor
          FileTransfer.make_parents(@name, @file_id)
          unlink if (st = @existing) && (st.nlink > 1 || st.symlink?)
          mode = @permissions == -1 ? 0o666 : @permissions.to_i
          flags = LibC::O_RDWR | LibC::O_CREAT | LibC::O_TRUNC | LibC::O_CLOEXEC | LibC::O_NOFOLLOW
          fd = LibC.open(@name.check_no_null_byte, flags, mode)
          raise File::Error.from_errno("Failed to open the file", file: @name) if fd < 0
          IO::FileDescriptor.new(fd)
        end

        private def unlink : Nil
          File.delete?(@name)
          @existing = nil
        end

        # Makes the link once its target arrived: `fid:ID` (relative to
        # this file's directory for symlinks), `fid_abs:ID` or `path:PATH`.
        private def link(files : Hash(String, DestFile)) : Nil
          spec = String.new(@target.to_slice).scrub
          dir = FileTransfer.make_parents(@name, @file_id)
          target =
            if id = spec.lchop?("fid:")
              path = known(files, id)
              @kind.symlink? ? Path[path].relative_to(dir).to_s : path
            elsif id = spec.lchop?("fid_abs:")
              known(files, id)
            elsif path = spec.lchop?("path:")
              @kind.link? && !Path[path].absolute? ? Path[dir].join(path).to_s : path
            else
              raise Failure.new("EINVAL", "Unknown link target type", @file_id)
            end
          unlink
          @kind.symlink? ? File.symlink(target, @name) : File.link(target, @name)
          close
          apply_metadata(nofollow: true)
        end

        private def known(files : Hash(String, DestFile), id : String) : String
          files[id]?.try(&.name) || raise Failure.new("EINVAL", "No file with the file_id #{id}", @file_id)
        end
      end

      # ---- files read from here

      # :nodoc:
      class Outgoing < Session
        getter specs = [] of {String, String}
        property? listed = false
        @expected : Int64
        @allowed = Set(String).new
        @queue = Deque(SourceFile).new
        @active : SourceFile? = nil

        def initialize(cmd : Command)
          super
          @expected = cmd.size
        end

        def complete? : Bool
          @specs.size >= @expected
        end

        def add_spec(cmd : Command) : Nil
          raise Failure.new("EINVAL", "Too many file specs") if complete? || @specs.size > 8192
          @specs << {cmd.file_id, cmd.name}
        end

        def allow(path : String) : Nil
          @allowed << path
        end

        # Queues the file *cmd* asks for; only listed paths may be read.
        def queue(cmd : Command) : Nil
          raise Failure.new("EINVAL", "Too many queued files", cmd.file_id) if @queue.size > 32768
          raise Failure.new("EINVAL", "Delta transfers are not supported", cmd.file_id) if cmd.rsync?
          path = FileTransfer.resolve(cmd.name)
          raise Failure.new("EPERM", "#{path} was not listed", cmd.file_id) unless @allowed.includes?(path)
          @queue << SourceFile.new(cmd.file_id, path, cmd.zlib?)
        end

        def sending? : Bool
          @listed && accepted? && (!@active.nil? || !@queue.empty?)
        end

        def active_file_id : String
          @active.try(&.file_id) || ""
        end

        def next_chunk : Command?
          touch
          f = @active ||= @queue.shift?
          return unless f
          cmd = f.next_chunk
          if cmd.action.end_data?
            f.close
            @active = nil
          end
          cmd
        end

        def close : Nil
          @active.try &.close
          @queue.each &.close
          @queue.clear
          @active = nil
        end
      end

      # :nodoc:
      class SourceFile
        getter file_id : String
        @io : File? = nil
        @deflater : Compress::Zlib::Writer? = nil
        @out = IO::Memory.new
        @pos = 0
        @eof = false
        @buf = Bytes.new(64 * 1024)

        def initialize(@file_id : String, path : String, zlib : Bool)
          st = FileTransfer.lstat(path) || raise File::Error.from_errno("Failed to read the file", file: path)
          raise Failure.new("EINVAL", "Cannot send a directory", @file_id) if st.directory?
          if st.symlink?
            @out.write(File.readlink(path).to_slice)
            @eof = true
          else
            io = @io = File.open(path, "rb")
            @deflater = Compress::Zlib::Writer.new(@out) if zlib
            io
          end
        end

        # Returns the next `data` command, or `end_data` with the last
        # bytes.
        def next_chunk : Command
          while @out.size - @pos < CHUNK && !@eof
            fill
          end
          take = Math.min(CHUNK, @out.size - @pos)
          last = @eof && take == @out.size - @pos
          cmd = Command.new(last ? Action::EndData : Action::Data, file_id: @file_id)
          cmd.data = @out.to_slice[@pos, take].dup
          @pos += take
          if @pos == @out.size
            @out.clear
            @pos = 0
          end
          cmd
        end

        def close : Nil
          @io.try &.close
          @io = nil
        end

        private def fill : Nil
          io = @io.not_nil!
          n = io.read(@buf)
          if n == 0
            @eof = true
            @deflater.try &.close
            close
            return
          end
          @out.seek(0, IO::Seek::End)
          if d = @deflater
            d.write(@buf[0, n])
            d.flush
          else
            @out.write(@buf[0, n])
          end
        end
      end

      # :nodoc:
      #
      # Lists the metadata of the requested paths: directories walked, links
      # not followed, hard links and symlinks to listed files naming them.
      class Listing
        @entries = {} of {UInt64, UInt64} => Array(Command)
        @errors = [] of Status
        @count = 0

        def initialize(@specs : Array({String, String}))
        end

        def run : {Array(Command), Array(Status)}
          @specs.each do |(spec_id, spec)|
            path = FileTransfer.resolve(spec)
            st = FileTransfer.lstat(path)
            unless st
              @errors << Status.new(Errno.value.to_s, "Failed to read spec", spec_id)
              next
            end
            unless st.symlink? || File::Info.readable?(path)
              @errors << Status.new("EPERM", "No permission to read spec", spec_id)
              next
            end
            unless e = add(path, spec_id, st, "")
              @errors << Status.new("EINVAL", "Not a valid filetype", spec_id)
              next
            end
            walk(e, spec_id) if e.kind.directory?
          end
          entries = [] of Command
          @entries.each_value do |list|
            base = list.first
            link_symlink(base) if base.kind.symlink?
            entries << base
            next unless base.kind.regular?
            list.each do |e|
              next if e.same?(base) || !e.kind.regular?
              e.kind = Kind::Link
              e.data = base.status.to_slice
              entries << e
            end
          end
          {entries, @errors}
        end

        private def add(path : String, spec_id : String, st : Stat, parent : String) : Command?
          kind = st.kind || return nil
          e = Command.new(Action::File, file_id: spec_id)
          e.kind = kind
          e.name = path
          e.mtime = st.mtime
          e.permissions = st.permissions
          e.size = st.size
          e.status = (@count += 1).pred.to_s
          e.parent = parent
          (@entries[{st.dev, st.ino}] ||= [] of Command) << e
          e
        end

        private def walk(dir : Command, spec_id : String) : Nil
          children = Dir.children(dir.name).sort! rescue return
          children.each do |child|
            path = File.join(dir.name, child)
            next unless (st = FileTransfer.lstat(path)) && (e = add(path, spec_id, st, dir.status))
            walk(e, spec_id) if e.kind.directory?
          end
        end

        # Names the listed file a symlink points to, if any.
        private def link_symlink(e : Command) : Nil
          real = File.realpath(e.name) rescue return
          st = FileTransfer.lstat(real) || return
          @entries[{st.dev, st.ino}]?.try { |t| e.data = t.first.status.to_slice }
        end
      end

      # ---- the file system

      # :nodoc:
      record Stat, mode : UInt32, size : Int64, mtime : Int64, dev : UInt64, ino : UInt64, nlink : UInt64 do
        def directory? : Bool
          mode & 0o170000 == 0o040000
        end

        def symlink? : Bool
          mode & 0o170000 == 0o120000
        end

        def regular? : Bool
          mode & 0o170000 == 0o100000
        end

        def kind : Kind?
          symlink? ? Kind::Symlink : directory? ? Kind::Directory : regular? ? Kind::Regular : nil
        end

        def permissions : Int64
          (mode & 0o7777).to_i64
        end
      end

      # :nodoc:
      #
      # Returns what `lstat(2)` says of *path*; nil when it fails, with
      # `Errno.value` set.
      def self.lstat(path : String) : Stat?
        st = uninitialized LibC::Stat
        return nil unless LibC.lstat(path.check_no_null_byte, pointerof(st)) == 0
        mtime = st.st_mtim.tv_sec.to_i64 * 1_000_000_000 + st.st_mtim.tv_nsec.to_i64
        Stat.new(st.st_mode.to_u32, st.st_size.to_i64, mtime, st.st_dev.to_u64, st.st_ino.to_u64, st.st_nlink.to_u64)
      end

      # :nodoc:
      #
      # Makes the parent directories of *path* and returns its directory.
      def self.make_parents(path : String, file_id : String) : String
        dir = File.dirname(path)
        Dir.mkdir_p(dir)
        dir
      rescue ex : File::Error
        raise Failure.new(ex.os_error.try(&.to_s) || "EIO", "Failed to create the directory #{dir}", file_id)
      end

      # :nodoc:
      #
      # Sets the access and modification times of *path* to *ns*
      # nanoseconds since the epoch.
      def self.set_mtime(path : String, ns : Int64, nofollow : Bool) : Nil
        t = LibC::Timespec.new(tv_sec: ns // 1_000_000_000, tv_nsec: ns % 1_000_000_000)
        times = StaticArray[t, t]
        flag = nofollow ? LibC::AT_SYMLINK_NOFOLLOW : 0
        return if LibC.utimensat(LibC::AT_FDCWD, path.check_no_null_byte, times, flag) == 0
        raise File::Error.from_errno("Failed to set the modification time", file: path)
      end

      # :nodoc:
      #
      # Inflates zlib data as it arrives.
      class Inflater
        getter? done = false
        @buf = Bytes.new(64 * 1024)

        def initialize
          @stream = LibZ::ZStream.new
          @stream.zalloc = LibZ::AllocFunc.new { |_, items, size| GC.malloc(items * size) }
          @stream.zfree = LibZ::FreeFunc.new { |_, address| GC.free(address) }
          ret = LibZ.inflateInit2(pointerof(@stream), LibZ::MAX_BITS, LibZ.zlibVersion, sizeof(LibZ::ZStream))
          raise Failure.new("EIO", "Cannot start zlib: #{ret}") unless ret.ok?
          @open = true
        end

        def feed(data : Bytes, & : Bytes ->) : Nil
          return if @done || data.empty?
          @stream.next_in = data.to_unsafe
          @stream.avail_in = data.size.to_u32
          loop do
            @stream.next_out = @buf.to_unsafe
            @stream.avail_out = @buf.size.to_u32
            ret = LibZ.inflate(pointerof(@stream), LibZ::Flush::NO_FLUSH)
            n = @buf.size - @stream.avail_out
            yield @buf[0, n] if n > 0
            if ret.stream_end?
              @done = true
              break
            end
            break if ret.buf_error?
            raise Failure.new("EINVAL", "Corrupt compressed data") unless ret.ok?
            break if @stream.avail_in == 0 && @stream.avail_out != 0
          end
        end

        def close : Nil
          return unless @open
          @open = false
          LibZ.inflateEnd(pointerof(@stream))
        end

        def finalize
          close
        end
      end
    end
  end
end
