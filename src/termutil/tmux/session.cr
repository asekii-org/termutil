require "./control"
require "./layout"

module TermUtil::Tmux
  # A tmux window: its panes laid out by `#layout`.
  class Window
    # Returns the tmux window id (`@N`).
    getter id : Int32
    # Returns the window's name.
    getter name = ""
    # Returns how the panes are laid out, nil until tmux reports it.
    getter layout : Layout?
    # Returns the pane that has the focus.
    getter active_pane : Int32?
    # Returns whether one pane fills the window.
    getter? zoomed = false
    protected setter name, layout, active_pane, zoomed

    # The window with tmux id *id*.
    def initialize(@id : Int32)
    end

    # Returns the panes in layout order.
    def panes : Array(Int32)
      @layout.try(&.panes) || [] of Int32
    end
  end

  # A tmux pane, shown through its own `Terminal`.
  class Pane
    # Returns the tmux pane id (`%N`).
    getter id : Int32
    # Returns the id of the window holding the pane.
    getter window : Int32
    # Returns the emulator holding the pane's screen.
    getter terminal : Terminal
    protected setter window
    # Output arriving before the pane's screen was read is in that screen.
    protected property? loading = true

    # Pane *id* of window *window*, its screen *cols* x *rows* cells.
    def initialize(@id : Int32, @window : Int32, cols : Int32, rows : Int32, options : Terminal::Options)
      @terminal = Terminal.new(cols, rows, options)
    end

    # Returns the screen's width in cells.
    def cols : Int32
      @terminal.cols
    end

    # Returns the screen's height in cells.
    def rows : Int32
      @terminal.rows
    end
  end

  # A tmux control mode session (`tmux -CC`) running in a terminal: its
  # windows and panes, and commands to drive it. `Terminal#tmux` returns it
  # while tmux runs.
  class Session
    # Keys of one `send-keys` command.
    private KEYS_CHUNK     = 256
    private WINDOWS_FORMAT = "\#{window_id} \#{window_active} \#{window_zoomed_flag} \#{window_layout} \#{window_name}"
    private PANE_FORMAT    = "\#{cursor_x} \#{cursor_y} \#{alternate_on} \#{history_size}"

    # Returns the session's windows.
    getter windows = [] of Window
    # Returns the panes by id.
    getter panes = {} of Int32 => Pane
    # Returns the session's name.
    getter session_name : String?
    # Returns why tmux ended control mode, once it did.
    getter exit_reason : String?
    # Returns the window the client shows.
    getter current_window : Int32?
    # Counts changes to windows, panes and their screens.
    getter generation = 0

    @control = Control.new
    @replies = Deque(Proc(Notification::Reply, Nil)?).new
    @started = false
    @held = [] of String
    @cols : Int32
    @rows : Int32

    protected def initialize(@host : Terminal, @cols : Int32, @rows : Int32)
      # The first reply answers the command that started tmux.
      @replies << ->(_r : Notification::Reply) { start }
    end

    # Returns window *id*, nil when there is none.
    def window(id : Int32) : Window?
      @windows.find(&.id.==(id))
    end

    # Returns pane *id*, nil when there is none.
    def pane(id : Int32) : Pane?
      @panes[id]?
    end

    # Returns the window the client shows, nil before tmux told it.
    def window : Window?
      @current_window.try { |id| window(id) } || @windows.first?
    end

    # Returns the pane with the focus in the window shown.
    def active_pane : Pane?
      window.try(&.active_pane).try { |id| @panes[id]? }
    end

    # Runs the tmux command *line*; the block gets the reply.
    def command(line : String, &block : Notification::Reply ->) : Nil
      send(line, block)
    end

    # Runs the tmux command *line*.
    def command(line : String) : Nil
      send(line, nil)
    end

    private def send(line : String, block : Proc(Notification::Reply, Nil)?) : Nil
      if @started
        @host.tmux_write("#{line}\n")
      else
        @held << line
      end
      @replies << block
    end

    # Tells tmux the size of the client.
    def resize(cols : Int32, rows : Int32) : Nil
      @cols = cols
      @rows = rows
      command("refresh-client -C #{cols},#{rows}")
    end

    # Opens a new window.
    def new_window : Nil
      command("new-window")
    end

    # Splits *pane* side by side (*horizontal*) or stacked.
    def split(pane : Int32, horizontal : Bool) : Nil
      command("split-window #{horizontal ? "-h" : "-v"} -t %#{pane}")
    end

    # Gives *pane* the focus in its window.
    def select_pane(pane : Int32) : Nil
      command("select-pane -t %#{pane}")
    end

    # Shows *window* in the client.
    def select_window(window : Int32) : Nil
      command("select-window -t @#{window}")
    end

    # Closes *pane*.
    def kill_pane(pane : Int32) : Nil
      command("kill-pane -t %#{pane}")
    end

    # Closes *window* and its panes.
    def kill_window(window : Int32) : Nil
      command("kill-window -t @#{window}")
    end

    # Zooms *pane* to fill its window, or back.
    def zoom(pane : Int32) : Nil
      command("resize-pane -Z -t %#{pane}")
    end

    # Detaches the client, ending control mode.
    def detach : Nil
      command("detach-client")
    end

    # Sends *data* to pane *pane* as typed keys.
    def send_keys(pane : Int32, data : Bytes) : Nil
      data.each_slice(KEYS_CHUNK) do |chunk|
        line = String.build do |io|
          io << "send-keys -H -t %" << pane
          chunk.each { |b| io << ' '; b.to_s(io, 16, precision: 2) }
        end
        command(line)
      end
    end

    # Sends what each pane's terminal has for its program (replies, keys).
    def flush : Nil
      @panes.each_value do |p|
        send_keys(p.id, p.terminal.take_output) if p.terminal.output?
      end
    end

    protected def feed(data : Bytes) : Nil
      @control.feed(data) { |n| handle(n) }
      flush
    end

    private def handle(n : Notification::Any) : Nil
      case n
      in Notification::Reply
        @replies.shift?.try &.call(n)
      in Notification::Output
        if (p = @panes[n.pane]?) && !p.loading?
          p.terminal.feed(n.data)
          changed
        end
      in Notification::LayoutChanged
        if (w = window(n.window)) && (layout = Layout.parse?(n.layout))
          w.zoomed = n.zoomed
          apply(w, layout)
          prune
          changed
        end
      in Notification::WindowAdded
        list_windows
      in Notification::SessionChanged
        @session_name = n.name
        list_windows
      in Notification::WindowClosed
        if w = window(n.window)
          @windows.delete(w)
          prune
          changed
        end
      in Notification::WindowRenamed
        window(n.window).try { |w| w.name = n.name; changed }
      in Notification::WindowPaneChanged
        window(n.window).try { |w| w.active_pane = n.pane; changed }
      in Notification::SessionWindowChanged
        @current_window = n.window
        changed
      in Notification::PaneOutputPaused
        command("refresh-client -A '%#{n.pane}:continue'") if n.paused
      in Notification::Exit
        @exit_reason = n.reason
      end
    end

    private def start : Nil
      @started = true
      held = @held
      @held = [] of String
      held.each { |line| @host.tmux_write("#{line}\n") }
      command("refresh-client -C #{@cols},#{@rows}")
      list_windows
      command("display-message -p '\#{window_id}'") do |r|
        if r.ok && (id = r.lines.first?.try(&.lchop('@').to_i?))
          @current_window = id
          changed
        end
      end
    end

    private def list_windows : Nil
      command("list-windows -F '#{WINDOWS_FORMAT}'") do |reply|
        next unless reply.ok
        seen = [] of Window
        reply.lines.each do |line|
          fields = line.split(' ', 5)
          next unless fields.size >= 4
          next unless (wid = fields[0].lchop('@').to_i?) && (layout = Layout.parse?(fields[3]))
          w = window(wid) || Window.new(wid)
          w.name = fields[4]? || ""
          w.zoomed = fields[2] == "1"
          @current_window = wid if fields[1] == "1"
          apply(w, layout)
          seen << w
          command("display-message -p -t @#{wid} '\#{pane_id}'") do |r|
            r.lines.first?.try(&.lchop('%').to_i?).try { |pid| w.active_pane = pid; changed }
          end
        end
        @windows = seen
        prune
        changed
      end
    end

    # Lays the panes of *w* out as *layout*, reading new ones from tmux.
    private def apply(w : Window, layout : Layout) : Nil
      w.layout = layout
      w.active_pane ||= layout.panes.first?
      layout.each_pane do |id, cell|
        if pane = @panes[id]?
          pane.window = w.id
          pane.terminal.resize(cell.width, cell.height) unless pane.cols == cell.width && pane.rows == cell.height
        else
          pane = @panes[id] = Pane.new(id, w.id, cell.width, cell.height, @host.options)
          read(pane)
        end
      end
    end

    # Drops the panes no window shows.
    private def prune : Nil
      live = @windows.flat_map(&.panes).to_set
      @panes.reject! { |id, _| !live.includes?(id) }
    end

    # Reads the history, screen and cursor of *pane*.
    private def read(pane : Pane) : Nil
      target = "-t %#{pane.id}"
      history = [] of String
      fields = [] of String
      command("display-message -p #{target} '#{PANE_FORMAT}'") { |c| fields = c.lines.first?.try(&.split(' ')) || fields }
      # With no history, tmux's -E -1 would return the screen's first row.
      command("capture-pane -p -e -C -q -S - -E -1 #{target}") do |r|
        history = r.lines if r.ok && (fields[3]?.try(&.to_i?) || 0) > 0
      end
      command("capture-pane -p -e -C -q #{target}") do |r|
        screen = r.ok ? r.lines : [] of String
        load(pane, history, screen, fields[0]?.try(&.to_i?) || 0, fields[1]?.try(&.to_i?) || 0, fields[2]? == "1")
        pane.loading = false
      end
    end

    private def load(pane : Pane, history : Array(String), screen : Array(String), x : Int32, y : Int32,
                     alt : Bool) : Nil
      t = pane.terminal
      history.each { |line| t.feed(Tmux.unescape(line.to_slice)); t.feed("\r\n") }
      t.feed("\r\n" * t.rows) unless history.empty?
      t.feed("\e[?1049h") if alt
      t.feed("\e[H\e[2J")
      screen.each_with_index do |line, i|
        t.feed("\e[#{i + 1};1H")
        t.feed(Tmux.unescape(line.to_slice))
      end
      t.feed("\e[0m\e[#{y + 1};#{x + 1}H")
      t.take_output
      changed
    end

    private def changed : Nil
      @generation &+= 1
      @host.tmux_changed
    end
  end
end
