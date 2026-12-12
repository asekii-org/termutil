require "../base"
require "../vt/parser"
require "../screen/screen"
require "./modes"
require "./options"
require "./events"

module TermUtil
  # A headless VT510 terminal: feed it what a program writes and read the
  # screen, the replies and the events it produced.
  #
  # ```
  # term = TermUtil::Terminal.new(80, 24)
  # term.feed("\e[1mhello\r\n")
  # term.row_text(0)           # => "hello"
  # term.cell(0, 0).attr.bold? # => true
  # term.feed("\e[6n")
  # String.new(term.take_output) # => "\e[2;1R"
  # ```
  #
  # Keys, text, pastes, focus and mouse reports for the program also go
  # to `#take_output`.
  class Terminal
    getter options : Options
    # Returns the window title the program set.
    getter title = ""
    # Returns the icon title the program set.
    getter icon_title = ""
    # Returns the cursor style DECSCUSR set: 0-1 blinking block, 2 block,
    # 3 blinking underline, 4 underline, 5 blinking bar, 6 bar.
    getter cursor_style = 0

    @modes = Modes.new
    @parser = VT::Parser.new
    @pages : Array(Screen)
    @alt : Screen
    @status : Screen
    @screen : Screen
    # Page the cursor is on, page shown.
    @page = 0
    @shown = 0
    @height : Int32
    @output = IO::Memory.new
    @events = [] of AnyEvent
    # S8C1T: replies use 8-bit C1 controls.
    @c1 = false
    @level : Int32
    # DECSSDT: 0 none, 1 indicator, 2 host-writable status line.
    @status_type = 0
    # DECSASD: output goes to the status line.
    @on_status = false
    # DECSACE: DECCARA and DECRARA work on the text stream.
    @stream_attrs = false
    @scroll_speed = 0
    # DECUDK: what each user-defined key sends, by its number (17-34).
    @udk = {} of Int32 => Bytes
    # DECAUPSS: the user-preferred supplemental set.
    @upss = Charset::DECSupplemental
    @dcs = DcsKind::None
    @dcs_params = VT::Params.new
    @dcs_data = IO::Memory.new
    # Bytes of a VT52 ESC Y still to come, and the row it gave.
    @vt52_need = 0
    @vt52_row = 0
    @full_damage = true
    # The top row shown while the view is scrolled into the history.
    @view : Pin? = nil

    private enum DcsKind
      None
      RequestSetting
      UserKeys
      RestoreState
      UserSupplemental
      Sixel
      Tmux
      Capabilities
      Resources
    end

    # Creates a terminal of *cols* x *rows* cells.
    def initialize(cols : Int32, rows : Int32, @options : Options = Options.new)
      cols = Math.max(cols, 1)
      rows = Math.max(rows, 1)
      @height = rows
      @level = @options.level.clamp(1, 5)
      @pages = [new_screen(cols, rows, @options.history)]
      @alt = new_screen(cols, rows, 0)
      @status = new_screen(cols, 1, 0)
      @screen = @pages[0]
    end

    private def new_screen(cols : Int32, rows : Int32, history : Int32) : Screen
      Screen.new(cols, rows, history, @modes, @options.ambiguous)
    end

    # Returns the columns.
    def cols : Int32
      @screen.cols
    end

    # Returns the rows of the main area (without a status line).
    def rows : Int32
      main.rows
    end

    # Returns the rows of the whole terminal, status line included.
    def height : Int32
      @height
    end

    # The screen of the main area the cursor is on.
    private def main : Screen
      @modes[Mode::AltScreen] ? @alt : @pages[@page]
    end

    # :nodoc:
    # The screen shown in the main area.
    def shown_screen : Screen
      @modes[Mode::AltScreen] ? @alt : page(@shown)
    end

    # :nodoc:
    def status_screen : Screen?
      @status if @status_type == 2
    end

    private def page(n : Int32) : Screen
      while @pages.size <= n
        @pages << new_screen(@pages[0].cols, @pages[0].rows, 0)
      end
      @pages[n]
    end

    # Returns whether *mode* is set.
    def mode?(mode : Mode) : Bool
      @modes[mode]
    end

    # Returns the cursor's column and row in the main area (row `#rows` on
    # the status line).
    def cursor : {Int32, Int32}
      c = @screen.cursor
      {c.x, @on_status ? rows : c.y}
    end

    # Returns whether the cursor shows: DECTCEM set, the cursor's page
    # shown and the view at the bottom.
    def cursor_visible? : Bool
      @modes[Mode::CursorVisible] && (@on_status || @modes[Mode::AltScreen] || @page == @shown) && @view.nil?
    end

    # Feeds output of the program.
    def feed(data : Bytes | String) : Nil
      @parser.feed(data.is_a?(String) ? data.to_slice : data, self)
      flush_tmux
    end

    # Returns and clears what the terminal sends to the program: replies,
    # keys, text and reports.
    def take_output : Bytes
      bytes = @output.to_slice.dup
      @output.clear
      bytes
    end

    # Returns whether output for the program is waiting.
    def output? : Bool
      !@output.empty?
    end

    # Yields and clears the events the program caused.
    def each_event(& : AnyEvent ->) : Nil
      events = @events
      @events = [] of AnyEvent
      events.each { |e| yield e }
    end

    # Returns the text of row *y* of the main area, trailing blanks dropped.
    # Rows count from the screen's top; negative rows are history, down to
    # `-history_size`.
    #
    # Raises `IndexError` when *y* is outside history and screen.
    def row_text(y : Int32) : String
      main.row_text(y)
    end

    # Returns the text of the status line.
    def status_text : String
      @status.row_text(0)
    end

    # Returns the cell at column *x*, row *y* of the main area; rows count
    # as in `#row_text`.
    #
    # Raises `IndexError` when *x* or *y* is outside the main area and its
    # history.
    def cell(x : Int32, y : Int32) : Cell
      main.cell(x, y)
    end

    # Returns the rows of history.
    def history_size : Int32
      shown_screen.list.history
    end

    # Returns the rows of history and of the main area together.
    def line_count : Int32
      history_size + rows
    end

    # Compresses the history now. Output keeps up to 16 MiB of history
    # uncompressed, so a flood spends no time on rows it soon drops; call
    # this once output pauses.
    def compact : Nil
      @pages.each(&.list.compact)
    end

    # Resets the terminal as RIS (`ESC c`) does, or with *hard* false as
    # DECSTR (`CSI ! p`).
    def reset(hard : Bool = true) : Nil
      hard ? ris : soft_reset
    end

    # Changes the size to *cols* x *rows* and sends `Event::SizeChanged`;
    # a status line takes the last row.
    def resize(cols : Int32, rows : Int32) : Nil
      cols = Math.max(cols, 1)
      rows = Math.max(rows, 1)
      @height = rows
      main_rows = Math.max(rows - (@status_type == 2 ? 1 : 0), 1)
      @pages.each_with_index { |s, i| s.resize(cols, main_rows, @options.reflow && i == 0) }
      @alt.resize(cols, main_rows, false)
      @status.resize(cols, 1, false)
      @full_damage = true
      @extra_cursors.clear
      smooth_clear
      size_report if @modes[Mode::InBandResize]
      @events << Event::SizeChanged.new(cols, rows)
    end

    # ---- the view

    # Scrolls the view *lines* rows into the history (negative: back
    # toward the bottom).
    def scroll_view(lines : Int32) : Nil
      list = shown_screen.list
      top = view_top - lines
      top = top.clamp(list.first_shown, list.active_top)
      if (pin = @view)
        list.untrack(pin) rescue nil
        @view = nil
      end
      @view = list.track(Pin.new(list.at(top).page, list.at(top).row, 0)) if top < list.active_top
      @full_damage = true
    end

    # Returns the rows the view is scrolled into the history.
    def view_offset : Int32
      list = shown_screen.list
      list.active_top - view_top
    end

    # Puts the view back at the bottom.
    def scroll_to_bottom : Nil
      scroll_view(-view_offset) if @view
    end

    # :nodoc:
    # Index of the view's top row in the shown screen's rows.
    def view_top : Int32
      list = shown_screen.list
      return list.active_top unless pin = @view
      list.index(pin.ref).clamp(list.first_shown, list.active_top)
    end

    # :nodoc:
    # Yields each row of the main area's view.
    def each_view_row(& : Int32, Ref ->) : Nil
      list = shown_screen.list
      if pin = @view
        ref = pin.ref
        list.rows.times do |y|
          yield y, ref
          ref = list.offset(ref, 1) || break
        end
      else
        list.rows.times { |y| yield y, list[y] }
      end
    end

    # :nodoc:
    # Returns and clears whether everything must be drawn again.
    def take_full_damage : Bool
      d = @full_damage
      @full_damage = false
      d
    end

    private def damage : Nil
      @full_damage = true
    end

    # ---- parser handler

    # :nodoc:
    def print(rune : UInt32) : Nil
      return copy_rune(rune) if @iterm_copy
      return if vt52_address(rune)
      @screen.print(rune)
    end

    # :nodoc:
    def print_ascii(bytes : Bytes) : Nil
      return copy_bytes(bytes) if @iterm_copy
      while @vt52_need > 0 && !bytes.empty?
        vt52_address(bytes[0].to_u32)
        bytes = bytes[1..]
      end
      @screen.print_ascii(bytes) unless bytes.empty?
    end

    # :nodoc:
    def execute(byte : UInt8) : Nil
      return copy_rune(byte.to_u32) if @iterm_copy && byte.in?(0x09, 0x0a, 0x0d)
      @vt52_need = 0
      case byte
      when 0x05 then answerback
      when 0x07 then @events << Event::Bell.new
      when 0x08 then @screen.backspace
      when 0x09 then @screen.tab
      when 0x0a, 0x0b, 0x0c
        @screen.index
        @screen.carriage_return if @modes[Mode::Newline]
      when 0x0d then @screen.carriage_return
      when 0x0e then shift_out(1)
      when 0x0f then shift_out(0)
      end
    end

    private def shift_out(g : Int32) : Nil
      cs = @screen.charsets
      cs.gl = g
      @screen.charsets = cs
    end

    private def answerback : Nil
      @output << @options.answerback
    end

    # :nodoc:
    def osc_dispatch(data : Bytes, bell : Bool) : Nil
      text = String.new(data)
      code, _, arg = text.partition(';')
      osc(code.to_i? || return, arg, bell)
    end

    private def set_title(text : String) : Nil
      @title = text.scrub
      @events << Event::Title.new(@title)
    end

    private def set_icon(text : String) : Nil
      @icon_title = text.scrub
      @events << Event::IconTitle.new(@icon_title)
    end

    # :nodoc:
    def dcs_hook(params : VT::Params, prefix : UInt8, inter : UInt32, final : UInt8) : Nil
      @dcs_params = params
      @dcs_data.clear
      @dcs = case {prefix, inter, final.unsafe_chr}
             when {0, '$'.ord, 'q'} then DcsKind::RequestSetting
             when {0, 0, '|'}       then DcsKind::UserKeys
             when {0, '$'.ord, 't'} then DcsKind::RestoreState
             when {0, '!'.ord, 'u'} then DcsKind::UserSupplemental
             when {0, 0, 'q'}       then DcsKind::Sixel
             when {0, 0, 'p'}       then params[0] == 1000 ? DcsKind::Tmux : DcsKind::None
             when {0, '+'.ord, 'q'} then DcsKind::Capabilities
             when {0, '+'.ord, 'Q'} then DcsKind::Resources
             when {'='.ord, 0, 's'}
               pending_mode(params[0])
               DcsKind::None
             else DcsKind::None
             end
    end

    # :nodoc:
    def dcs_put(byte : UInt8) : Nil
      return @tmux_data.write_byte(byte) if @dcs.tmux?
      limit = @dcs.sixel? ? Graphics::LIMIT : 65536
      @dcs_data.write_byte(byte) unless @dcs.none? || @dcs_data.size >= limit
    end

    # :nodoc:
    def dcs_unhook : Nil
      if @dcs.tmux?
        flush_tmux
        tmux_ended
        @dcs = DcsKind::None
        return
      end
      if @dcs.sixel?
        sixel_image(@dcs_params[1], @dcs_data.to_slice)
        @dcs = DcsKind::None
        @dcs_data.clear
        return
      end
      data = String.new(@dcs_data.to_slice)
      case @dcs
      when .request_setting?   then request_setting(data)
      when .user_keys?         then user_keys(@dcs_params, data)
      when .restore_state?     then restore_state(@dcs_params[0], data)
      when .user_supplemental? then user_supplemental(@dcs_params[0], data)
      when .capabilities?      then request_capabilities(data)
      when .resources?         then request_resources(data)
      end
      @dcs = DcsKind::None
      @dcs_data.clear
    end

    # :nodoc:
    def esc_dispatch(inter : UInt32, final : UInt8) : Nil
      return vt52(final) unless @modes[Mode::Ansi]
      esc(inter, final)
    end

    # :nodoc:
    def csi_dispatch(params : VT::Params, prefix : UInt8, inter : UInt32, final : UInt8) : Nil
      return unless @modes[Mode::Ansi]
      return if inter == VT::Parser::INVALID
      pre = prefix == 0 ? 0_u32 : prefix.to_u32 - 0x3b
      csi(params, (pre << 24) | (inter << 8) | final)
    end
  end
end

require "./dispatch"
require "./osc"
require "./colors"
require "./selection"
require "./search"
require "./copy_mode"
require "./keyboard"
require "../graphics/kitty"
require "../graphics/animation"
require "../graphics/iterm"
require "../graphics/replay"
require "../graphics/placeholders"
require "../graphics/sixel"
require "./tmux"
require "./controls"
require "./sgr"
require "./reports"
require "./capabilities"
require "./pointer"
require "./clipboard"
require "./multi_cursor"
require "./vt52"
require "./window"
require "./device"
require "./iterm_osc"
require "./input"
require "./mouse"
require "./activation"
require "./glyph_protocol"
require "./sha256"
require "./program_status"
require "./program_resume"
require "./smooth_scroll"
require "./dnd"
require "./capture"
require "./file_transfer"
require "./resume_rules"
