module TermUtil::Tmux
  # What tmux tells a control client (`tmux -CC`), one record per
  # notification line or command reply.
  module Notification
    # The reply to a command: its output *lines*; *ok* is false when the
    # command failed (`%error`).
    record Reply, ok : Bool, lines : Array(String)

    # Pane *pane* wrote *data* (`%output`, `%extended-output`).
    record Output, pane : Int32, data : Bytes

    # The layout of window *window* changed to *layout*; *zoomed* when one
    # pane fills the window.
    record LayoutChanged, window : Int32, layout : String, zoomed : Bool = false

    # Window *window* was added to the session.
    record WindowAdded, window : Int32

    # Window *window* closed or left the session.
    record WindowClosed, window : Int32

    # Window *window* was renamed to *name*.
    record WindowRenamed, window : Int32, name : String

    # The active pane of window *window* is now *pane*.
    record WindowPaneChanged, window : Int32, pane : Int32

    # The client is now attached to session *session*, named *name*.
    record SessionChanged, session : Int32, name : String

    # The current window of session *session* is now *window*.
    record SessionWindowChanged, session : Int32, window : Int32

    # Pane *pane* has paused output (`%pause`) or resumed it (`%continue`).
    record PaneOutputPaused, pane : Int32, paused : Bool

    # tmux ends control mode; *reason* says why, nil when it gave none.
    record Exit, reason : String?

    alias Any = Reply | Output | LayoutChanged | WindowAdded | WindowClosed | WindowRenamed |
                WindowPaneChanged | SessionChanged | SessionWindowChanged | PaneOutputPaused | Exit
  end

  # :nodoc:
  # Turns the bytes of a control mode session into notifications.
  class Control
    # Most bytes one line may hold; longer lines are dropped.
    MAX_LINE = 1 << 20

    # The notifications other than `%output` and the window ones.
    private SIMPLE = {
      "%exit"                   => :exit,
      "%layout-change"          => :layout,
      "%window-add"             => :window_add,
      "%window-close"           => :window_close,
      "%unlinked-window-close"  => :window_close,
      "%window-renamed"         => :window_renamed,
      "%window-pane-changed"    => :pane_changed,
      "%session-changed"        => :session_changed,
      "%session-window-changed" => :session_window,
      "%pause"                  => :pause,
      "%continue"               => :continue,
    }

    @line = IO::Memory.new
    @overflow = false
    # The lines of the reply being read; nil outside `%begin`…`%end`.
    @reply : Array(String)? = nil

    # Reads *data*, yielding each notification it completes.
    def feed(data : Bytes, & : Notification::Any ->) : Nil
      while i = data.index(0x0a_u8)
        put(data[0, i])
        line = @line.to_slice
        line = line[0, line.size - 1] if line.size > 0 && line[-1] == 0x0d
        unless @overflow
          notification = parse(line)
          yield notification if notification
        end
        @line.clear
        @overflow = false
        data = data[i + 1..]
      end
      put(data)
    end

    private def put(data : Bytes) : Nil
      return if @overflow
      if @line.size + data.size > MAX_LINE
        @overflow = true
        @line.clear
      else
        @line.write(data)
      end
    end

    private def parse(line : Bytes) : Notification::Any?
      if reply = @reply
        if prefix?(line, "%end ") || prefix?(line, "%error ")
          @reply = nil
          return Notification::Reply.new(line[1] == 'e'.ord && line[2] == 'n'.ord, reply)
        end
        reply << String.new(line)
        return
      end
      return output(line) if prefix?(line, "%output ")
      return extended_output(line) if prefix?(line, "%extended-output ")
      text = String.new(line)
      if text.starts_with?("%begin ")
        @reply = [] of String
        return
      end
      name, _, rest = text.partition(' ')
      return unless kind = SIMPLE[name]?
      args = rest.split(' ', 3)
      case kind
      when :exit
        Notification::Exit.new(rest.presence)
      when :layout
        flags = rest.split(' ')[3]? || ""
        id(args[0]?, '@').try { |w| Notification::LayoutChanged.new(w, args[1]? || "", flags.includes?('Z')) }
      when :window_add
        id(args[0]?, '@').try { |w| Notification::WindowAdded.new(w) }
      when :window_close
        id(args[0]?, '@').try { |w| Notification::WindowClosed.new(w) }
      when :window_renamed
        w, _, title = rest.partition(' ')
        id(w, '@').try { |i| Notification::WindowRenamed.new(i, title) }
      when :pane_changed
        w = id(args[0]?, '@')
        pane = id(args[1]?, '%')
        Notification::WindowPaneChanged.new(w, pane) if w && pane
      when :session_changed
        s, _, title = rest.partition(' ')
        id(s, '$').try { |i| Notification::SessionChanged.new(i, title) }
      when :session_window
        s = id(args[0]?, '$')
        w = id(args[1]?, '@')
        Notification::SessionWindowChanged.new(s, w) if s && w
      when :pause, :continue
        id(args[0]?, '%').try { |pane| Notification::PaneOutputPaused.new(pane, kind == :pause) }
      end
    end

    # `%output %<pane> <data>`.
    private def output(line : Bytes) : Notification::Output?
      rest = line[8..]
      return unless space = rest.index(0x20_u8)
      return unless pane = id(String.new(rest[0, space]), '%')
      Notification::Output.new(pane, Tmux.unescape(rest[space + 1..]))
    end

    # `%extended-output %<pane> <age> ... : <data>`.
    private def extended_output(line : Bytes) : Notification::Output?
      rest = line[17..]
      return unless space = rest.index(0x20_u8)
      return unless pane = id(String.new(rest[0, space]), '%')
      i = space
      while i + 2 < rest.size
        break if rest[i] == 0x20 && rest[i + 1] == ':'.ord && rest[i + 2] == 0x20
        i += 1
      end
      return unless i + 2 < rest.size
      Notification::Output.new(pane, Tmux.unescape(rest[i + 3..]))
    end

    private def prefix?(line : Bytes, text : String) : Bool
      line.size >= text.bytesize && line[0, text.bytesize] == text.to_slice
    end

    # The number of an id like `@3` with *sigil*; nil when *text* is none.
    private def id(text : String?, sigil : Char) : Int32?
      return unless text && text.starts_with?(sigil)
      text[1..].to_i?
    end
  end

  # :nodoc:
  # The bytes *data* stands for, its `\ooo` octal escapes (`%output`,
  # `capture-pane -C`) decoded.
  def self.unescape(data : Bytes) : Bytes
    return data.dup unless data.includes?('\\'.ord.to_u8)
    io = IO::Memory.new(data.size)
    i = 0
    while i < data.size
      b = data[i]
      if b == '\\'.ord && octal?(data, i + 1)
        io.write_byte(((data[i + 1] - 0x30) * 64 + (data[i + 2] - 0x30) * 8 + (data[i + 3] - 0x30)).to_u8!)
        i += 4
      elsif b == '\\'.ord && i + 1 < data.size && data[i + 1] == '\\'.ord
        io.write_byte(b)
        i += 2
      else
        io.write_byte(b)
        i += 1
      end
    end
    io.to_slice
  end

  private def self.octal?(data : Bytes, at : Int32) : Bool
    at + 2 < data.size && (0..2).all? { |k| 0x30 <= data[at + k] <= 0x37 }
  end
end
