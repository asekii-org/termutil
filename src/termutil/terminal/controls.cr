class TermUtil::Terminal
  # ---- cursor movement

  private def cuu(p : VT::Params) : Nil
    @screen.up(p[0, 1])
  end

  private def cud(p : VT::Params) : Nil
    @screen.down(p[0, 1])
  end

  private def cuf(p : VT::Params) : Nil
    @screen.forward(p[0, 1])
  end

  private def cub(p : VT::Params) : Nil
    @screen.back(p[0, 1])
  end

  private def cnl(p : VT::Params) : Nil
    @screen.down(p[0, 1])
    @screen.carriage_return
  end

  private def cpl(p : VT::Params) : Nil
    @screen.up(p[0, 1])
    @screen.carriage_return
  end

  private def cha(p : VT::Params) : Nil
    @screen.column_to(p[0, 1] - 1)
  end

  private def hpa(p : VT::Params) : Nil
    cha(p)
  end

  private def hpr(p : VT::Params) : Nil
    @screen.forward(p[0, 1])
  end

  private def cup(p : VT::Params) : Nil
    @screen.move_to(p[1, 1] - 1, p[0, 1] - 1)
  end

  private def vpa(p : VT::Params) : Nil
    @screen.row_to(p[0, 1] - 1)
  end

  private def vpr(p : VT::Params) : Nil
    @screen.down(p[0, 1])
  end

  private def cht(p : VT::Params) : Nil
    @screen.tab(p[0, 1])
  end

  private def cbt(p : VT::Params) : Nil
    @screen.back_tab(p[0, 1])
  end

  # ---- editing

  private def ich(p : VT::Params) : Nil
    @screen.insert_chars(p[0, 1])
  end

  private def dch(p : VT::Params) : Nil
    @screen.delete_chars(p[0, 1])
  end

  private def ech(p : VT::Params) : Nil
    @screen.erase_chars(p[0, 1])
  end

  private def il(p : VT::Params) : Nil
    @screen.insert_lines(p[0, 1])
  end

  private def dl(p : VT::Params) : Nil
    @screen.delete_lines(p[0, 1])
  end

  private def ed(p : VT::Params) : Nil
    list = @screen.list
    case p[0]
    when 3
      @screen.clear_history
      @graphics.delete(true) { |pl| pl.list.same?(list) && pl.index < list.active_top }
      damage
    when 2
      @screen.erase_display(2)
      @graphics.delete(true) { |pl| pl.list.same?(list) && pl.index >= list.active_top }
    when 22
      # Text and images go to the history; what stays on screen goes.
      @screen.scroll_out
      @screen.erase_display(2)
      @graphics.delete(true) { |pl| pl.list.same?(list) && pl.index >= list.active_top }
    else
      @screen.erase_display(p[0])
    end
  end

  private def decsed(p : VT::Params) : Nil
    @screen.erase_display(p[0], selective: true)
  end

  private def el(p : VT::Params) : Nil
    @screen.erase_line(p[0])
  end

  private def decsel(p : VT::Params) : Nil
    @screen.erase_line(p[0], selective: true)
  end

  private def su(p : VT::Params) : Nil
    @screen.scroll_up(p[0, 1])
  end

  private def sd(p : VT::Params) : Nil
    @screen.scroll_down(p[0, 1])
  end

  # `CSI Ps + T` (kitty): SD that brings scrolled-off rows back from the
  # history, on the main screen only.
  private def sd_history(p : VT::Params) : Nil
    if @modes[Mode::AltScreen]
      @screen.scroll_down(p[0, 1])
    else
      @screen.scroll_down_from_history(p[0, 1])
    end
  end

  private def sl(p : VT::Params) : Nil
    @screen.scroll_left(p[0, 1])
  end

  private def sr(p : VT::Params) : Nil
    @screen.scroll_right(p[0, 1])
  end

  private def decic(p : VT::Params) : Nil
    @screen.insert_columns(p[0, 1])
  end

  private def decdc(p : VT::Params) : Nil
    @screen.delete_columns(p[0, 1])
  end

  # REP: repeats the last printed character.
  private def rep(p : VT::Params) : Nil
    c = @screen.cursor
    x = c.pending? ? c.x : c.x - 1
    return if x < 0
    cell = @screen.cell(x, c.y)
    return if cell.rune == 0 || cell.attr.wdummy?
    Math.min(p[0, 1], 65535).times { @screen.print(cell.rune) }
  end

  # ---- tabs

  private def tbc(p : VT::Params) : Nil
    case p[0]
    when 0 then @screen.clear_tab
    when 3 then @screen.clear_tabs
    end
  end

  private def decst8c(p : VT::Params) : Nil
    @screen.reset_tabs if p[0] == 5
  end

  # ---- margins

  private def decstbm(p : VT::Params) : Nil
    @screen.set_margins(p[0, 1] - 1, p[1, @screen.rows] - 1)
  end

  # DECSLRM with left and right margins on, else SCOSC.
  private def decslrm(p : VT::Params) : Nil
    if @modes[Mode::LeftRightMargins]
      @screen.set_lr_margins(p[0, 1] - 1, p[1, @screen.cols] - 1)
    else
      @screen.save_cursor
    end
  end

  private def scorc(p : VT::Params) : Nil
    @screen.restore_cursor
  end

  # ---- modes

  private def sm(p : VT::Params) : Nil
    p.each { |n| set_mode(n, false, true) }
  end

  private def rm(p : VT::Params) : Nil
    p.each { |n| set_mode(n, false, false) }
  end

  private def decset(p : VT::Params) : Nil
    p.each { |n| set_mode(n, true, true) }
  end

  private def decrst(p : VT::Params) : Nil
    p.each { |n| set_mode(n, true, false) }
  end

  # Private modes XTSAVE without parameters leaves out: their change moves
  # the cursor, clears or resizes the screen.
  private UNSAVED = {Mode::Ansi, Mode::Columns132, Mode::Origin, Mode::LeftRightMargins, Mode::PageCoupling,
                     Mode::SynchronizedOutput}

  # The private modes XTSAVE saved, by number.
  @saved_modes = {} of Int32 => Bool

  # XTSAVE: saves the private modes given, every side-effect-free one
  # without parameters.
  private def xtsave(p : VT::Params) : Nil
    if p.empty?
      MODES.each do |(mode, dec, n, _)|
        @saved_modes[n] = @modes[mode] if dec && !UNSAVED.includes?(mode) && !FIXED_MODES.includes?(mode)
      end
    else
      p.each { |n| (mode = Modes.find(n, true)) && (@saved_modes[n] = @modes[mode]) }
    end
  end

  # XTRESTORE: restores the private modes given, all saved ones without
  # parameters.
  private def xtrestore(p : VT::Params) : Nil
    if p.empty?
      @saved_modes.each { |n, on| set_mode(n, true, on) }
    else
      p.each { |n| @saved_modes[n]?.try { |on| set_mode(n, true, on) } }
    end
  end

  private def set_mode(n : Int32, dec : Bool, on : Bool) : Nil
    if dec
      case n
      when 47, 1047 then return alt_screen(on, save: false, clear: n == 1047 && !on)
      when 1048     then return on ? @screen.save_cursor : @screen.restore_cursor
      when 1049     then return alt_screen(on, save: true, clear: on)
      end
    end
    return unless mode = Modes.find(n, dec)
    return if FIXED_MODES.includes?(mode)
    old = @modes[mode]
    @modes[mode] = on
    return if old == on
    case mode
    when .columns132?
      @modes[mode] = old unless @modes[Mode::AllowColumns]
      columns_changed(on) if @modes[Mode::AllowColumns]
    when .origin?
      @screen.move_to(0, 0)
    when .reverse_video?, .ansi?
      damage
    when .left_right_margins?
      @screen.reset_margins unless on
    when .page_coupling?
      show_page(@page) if on
    when .mouse_x10?, .mouse_buttons?, .mouse_drag?, .mouse_motion?
      # One tracking mode at a time.
      TRACKING.each { |m| @modes[m] = false unless m == mode } if on
      mouse_reset(on && @modes[Mode::MouseDetailed])
    when .mouse_detailed?
      mouse_reset(on)
    when .color_scheme_reports?
      @dark = dark?
    when .visibility_reports?
      visibility_report if on
    when .in_band_resize?
      size_report if on
    end
  end

  # Pending mode (`DCS = 1 s` begins, `DCS = 2 s` ends): the older form
  # of synchronized output (mode 2026).
  private def pending_mode(n : Int32) : Nil
    set_mode(2026, true, n == 1) if n.in?(1, 2)
  end

  # DECCOLM: 80 or 132 columns, asked of the embedder; clears the screen
  # unless DECNCSM.
  private def columns_changed(wide : Bool) : Nil
    @events << Event::Resize.new(wide ? 132 : 80, nil)
    @screen.reset_margins
    @screen.erase_display(2) unless @modes[Mode::NoClearOnColumns]
    @screen.move_to(0, 0)
  end

  private def alt_screen(on : Bool, save : Bool, clear : Bool) : Nil
    return if on == @modes[Mode::AltScreen]
    smooth_clear
    if on
      @pages[@page].save_cursor if save
      @alt.cursor = @pages[@page].cursor
      @modes[Mode::AltScreen] = true
      @alt.erase_display(2) if clear
    else
      @alt.erase_display(2) if clear
      @pages[@page].cursor = @alt.cursor
      @modes[Mode::AltScreen] = false
      @pages[@page].restore_cursor if save
      alt = @alt.list
      @graphics.delete(true) { |pl| pl.list.same?(alt) }
    end
    @extra_cursors.clear
    @events << Event::PointerChanged.new(pointer_shape) unless @pointer_main.empty? && @pointer_alt.empty?
    @screen = @on_status ? @status : main
    @screen.break_cluster
    leave_view
    damage
  end

  # ---- pages

  private def np(p : VT::Params) : Nil
    go_page(@page + p[0, 1], home: true)
  end

  private def pp(p : VT::Params) : Nil
    go_page(@page - p[0, 1], home: true)
  end

  private def ppa(p : VT::Params) : Nil
    go_page(p[0, 1] - 1, home: false)
  end

  private def ppr(p : VT::Params) : Nil
    go_page(@page + p[0, 1], home: false)
  end

  private def ppb(p : VT::Params) : Nil
    go_page(@page - p[0, 1], home: false)
  end

  private def go_page(n : Int32, home : Bool) : Nil
    return if @modes[Mode::AltScreen] || @on_status
    n = n.clamp(0, @options.pages.clamp(1, 6) - 1)
    return if n == @page
    cursor = @screen.cursor
    @page = n
    @screen = page(n)
    @screen.cursor = cursor
    @screen.move_to(0, 0) if home
    @screen.break_cluster
    show_page(n) if @modes[Mode::PageCoupling]
  end

  private def show_page(n : Int32) : Nil
    return if n == @shown
    @shown = n
    leave_view
    damage
  end

  private def leave_view : Nil
    if pin = @view
      @pages[0].list.untrack(pin)
      @view = nil
    end
  end

  # ---- status line

  private def decssdt(p : VT::Params) : Nil
    type = p[0]
    return unless 0 <= type <= 2
    return if type == @status_type
    had = @status_type == 2
    @status_type = type
    if type != 2 && @on_status
      @on_status = false
      @screen = main
    end
    resize(cols, @height) if had != (type == 2)
    damage
  end

  private def decsasd(p : VT::Params) : Nil
    on = p[0] == 1 && @status_type == 2
    return if on == @on_status
    @on_status = on
    @screen = on ? @status : main
    @screen.break_cluster
  end

  # ---- size requests

  private def decscpp(p : VT::Params) : Nil
    @events << Event::Resize.new(p[0] == 132 ? 132 : 80, nil)
  end

  private def decsnls(p : VT::Params) : Nil
    @events << Event::Resize.new(nil, p[0]) if p[0] > 0
  end

  # xterm window operations; 24 and above is DECSLPP.
  private def window_ops(p : VT::Params) : Nil
    case op = p[0]
    when 14
      cw, ch = @cell_pixels
      csi_reply { |io| io << "4;" << rows * ch << ';' << cols * cw << 't' }
    when 16
      cw, ch = @cell_pixels
      csi_reply { |io| io << "6;" << ch << ';' << cw << 't' }
    when 18
      csi_reply { |io| io << "8;" << rows << ';' << cols << 't' }
    when 22
      @titles << {@title, @icon_title}
      @titles.shift if @titles.size > 10
    when 23
      if saved = @titles.pop?
        set_title(saved[0]) unless saved[0] == @title
        set_icon(saved[1]) unless saved[1] == @icon_title
      end
    else
      @events << Event::Resize.new(nil, op) if op >= 24
    end
  end

  # ---- rendition and protection

  private def decsca(p : VT::Params) : Nil
    @screen.guarded = p[0] == 1
  end

  private def decscusr(p : VT::Params) : Nil
    @cursor_style = p[0] if 0 <= p[0] <= 6
  end

  # DECSSCLS: the scroll speed, 0 to 9; kept for DECRQSS only.
  private def decsscls(p : VT::Params) : Nil
    @scroll_speed = p[0] if 0 <= p[0] <= 9
  end

  # ---- rectangles

  # The rectangle of parameters *i* to *i* + 3 (top, left, bottom, right),
  # 0-based on the screen, nil when empty. With *stream* the left column
  # may lie right of the right one when the area spans rows (DECSACE).
  private def rect(p : VT::Params, i : Int32, s : Screen = @screen, stream : Bool = false) : {Int32, Int32, Int32, Int32}?
    if @modes[Mode::Origin]
      t = (p[i, 1] - 1 + s.top).clamp(s.top, s.bottom)
      l = (p[i + 1, 1] - 1 + s.left).clamp(s.left, s.right)
      b = (p[i + 2, s.bottom - s.top + 1] - 1 + s.top).clamp(s.top, s.bottom)
      r = (p[i + 3, s.right - s.left + 1] - 1 + s.left).clamp(s.left, s.right)
    else
      t = (p[i, 1] - 1).clamp(0, s.rows - 1)
      l = (p[i + 1, 1] - 1).clamp(0, s.cols - 1)
      b = (p[i + 2, s.rows] - 1).clamp(0, s.rows - 1)
      r = (p[i + 3, s.cols] - 1).clamp(0, s.cols - 1)
    end
    {t, l, b, r} if t <= b && (l <= r || (stream && t < b))
  end

  private def decfra(p : VT::Params) : Nil
    c = p[0]
    return unless 32 <= c <= 126 || 160 <= c <= 255
    return unless area = rect(p, 1)
    t, l, b, r = area
    @screen.fill_rect(c.to_u32, t, l, b, r)
  end

  private def decera(p : VT::Params) : Nil
    return unless area = rect(p, 0)
    t, l, b, r = area
    @screen.erase_rect(t, l, b, r)
  end

  private def decsera(p : VT::Params) : Nil
    return unless area = rect(p, 0)
    t, l, b, r = area
    @screen.erase_rect(t, l, b, r, selective: true)
  end

  private def deccra(p : VT::Params) : Nil
    return unless area = rect(p, 0)
    t, l, b, r = area
    src = page_for(p[4, 1])
    s = @screen
    if @modes[Mode::Origin]
      dt = p[5, 1] - 1 + s.top
      dl = p[6, 1] - 1 + s.left
    else
      dt = p[5, 1] - 1
      dl = p[6, 1] - 1
    end
    dst = page_for(p[7, 1])
    return unless 0 <= dt < dst.rows && 0 <= dl < dst.cols
    dst.copy_rect(src, t, l, b, r, dt, dl)
  end

  # The screen of page *n* (from 1) for rectangle copies.
  private def page_for(n : Int32) : Screen
    return @screen if @modes[Mode::AltScreen] || @on_status
    page((n - 1).clamp(0, @options.pages.clamp(1, 6) - 1))
  end

  # The flags of the SGR parameters DECCARA and DECRARA change.
  private RECT_ATTRS = {1 => Attr::Bold, 4 => Attr::Underline, 5 => Attr::Blink, 7 => Attr::Reverse,
                        8 => Attr::Invisible}

  private def deccara(p : VT::Params) : Nil
    return unless area = rect(p, 0, stream: @stream_attrs)
    t, l, b, r = area
    set = Attr::None
    clear = Attr::None
    (4...Math.max(p.size, 5)).each do |i|
      case n = p.raw(i) || 0
      when  0 then clear |= Attr::Bold | Attr::UL_MASK | Attr::Blink | Attr::Reverse | Attr::Invisible
      when 22 then clear |= Attr::Bold
      when 24 then clear |= Attr::UL_MASK
      when 25 then clear |= Attr::Blink
      when 27 then clear |= Attr::Reverse
      when 28 then clear |= Attr::Invisible
      else
        if f = RECT_ATTRS[n]?
          set |= f
          clear &= ~f
        end
      end
    end
    set &= ~clear
    @screen.change_attrs(t, l, b, r, set, clear, Attr::None, @stream_attrs)
  end

  private def decrara(p : VT::Params) : Nil
    return unless area = rect(p, 0, stream: @stream_attrs)
    t, l, b, r = area
    flip = Attr::None
    (4...Math.max(p.size, 5)).each do |i|
      n = p.raw(i) || 0
      if n == 0
        flip |= Attr::Bold | Attr::Underline | Attr::Blink | Attr::Reverse | Attr::Invisible
      elsif f = RECT_ATTRS[n]?
        flip |= f
      end
    end
    @screen.change_attrs(t, l, b, r, Attr::None, Attr::None, flip, @stream_attrs)
  end

  private def decsace(p : VT::Params) : Nil
    @stream_attrs = p[0] != 2
  end

  # ---- ESC sequences

  private def decsc : Nil
    @screen.save_cursor
  end

  private def decrc : Nil
    @screen.restore_cursor
  end

  private def deckpam : Nil
    @modes[Mode::NumericKeypad] = true
  end

  private def deckpnm : Nil
    @modes[Mode::NumericKeypad] = false
  end

  private def ind : Nil
    @screen.index
  end

  private def nel : Nil
    @screen.index
    @screen.carriage_return
  end

  private def hts : Nil
    @screen.set_tab
  end

  private def ri : Nil
    @screen.reverse_index
  end

  private def ss2 : Nil
    single_shift(2)
  end

  private def ss3 : Nil
    single_shift(3)
  end

  private def single_shift(g : Int32) : Nil
    cs = @screen.charsets
    cs.single = g
    @screen.charsets = cs
  end

  private def ls2 : Nil
    shift_out(2)
  end

  private def ls3 : Nil
    shift_out(3)
  end

  private def ls1r : Nil
    shift_right(1)
  end

  private def ls2r : Nil
    shift_right(2)
  end

  private def ls3r : Nil
    shift_right(3)
  end

  private def shift_right(g : Int32) : Nil
    cs = @screen.charsets
    cs.gr = g
    @screen.charsets = cs
  end

  private def decbi : Nil
    @screen.back_index
  end

  private def decfi : Nil
    @screen.forward_index
  end

  private def decid : Nil
    da1(VT::Params.new)
  end

  private def decdhl_top : Nil
    @screen.line_size = RowFlags::DoubleTop
  end

  private def decdhl_bottom : Nil
    @screen.line_size = RowFlags::DoubleBottom
  end

  private def decswl : Nil
    @screen.line_size = RowFlags::None
  end

  private def decdwl : Nil
    @screen.line_size = RowFlags::DoubleWidth
  end

  private def decaln : Nil
    @screen.align_test
  end

  private def s7c1t : Nil
    @c1 = false
  end

  private def s8c1t : Nil
    @c1 = true if @level >= 2
  end

  # ---- resets

  # DECSTR: soft reset.
  private def decstr(p : VT::Params) : Nil
    soft_reset
  end

  private def soft_reset : Nil
    smooth_clear
    @modes[Mode::CursorVisible] = true
    @modes[Mode::Insert] = false
    @modes[Mode::Origin] = false
    @modes[Mode::Autowrap] = false
    @modes[Mode::KeyboardLock] = false
    @modes[Mode::NumericKeypad] = false
    @modes[Mode::CursorKeys] = false
    @modes[Mode::LeftRightMargins] = false
    each_screen do |s|
      s.reset_margins
      c = s.cursor
      c.guarded = false
      c.charsets = CharsetState.new
      c.pending = false
      s.cursor = c
      s.pen = Style::DEFAULT
      s.forget_saved_cursor
    end
    @stream_attrs = false
    @sgr_stack.clear
  end

  private def each_screen(& : Screen ->) : Nil
    @pages.each { |s| yield s }
    yield @alt
    yield @status
  end

  # RIS: hard reset.
  private def ris : Nil
    smooth_clear
    @modes.reset
    each_screen(&.reset)
    @page = 0
    @shown = 0
    @screen = @pages[0]
    @c1 = false
    @level = @options.level.clamp(1, 5)
    @cursor_style = 0
    @scroll_speed = 0
    @sgr_stack.clear
    @on_status = false
    if @status_type == 2
      @status_type = 0
      resize(cols, @height)
    end
    @status_type = 0
    @stream_attrs = false
    @titles.clear
    @user_vars.clear
    clear_clipboard_state
    dnd_clear
    @udk.clear
    @upss = Charset::DECSupplemental
    @vt52_need = 0
    @kitty_main = [KeyboardFlags::None]
    @kitty_alt = [KeyboardFlags::None]
    @modify_other_keys = 0
    @colors.reset_all
    clear_color_stack
    clear_pointer_shapes
    @extra_cursors.clear
    @extra_cursor_text_color = @extra_cursor_color = nil
    @extra_text_spec = @extra_cursor_spec = "0"
    @graphics.clear
    @iterm_file = nil
    clear_glyphs
    clear_selection
    clear_search
    reset_statuses
    @notification = nil
    @saved_modes.clear
    mouse_reset
    leave_view
    damage
  end

  # DECSCL: conformance level and 7- or 8-bit replies; a soft reset.
  private def decscl(p : VT::Params) : Nil
    level = p[0, 65]
    return unless 61 <= level <= 65
    soft_reset
    @level = level - 60
    @c1 = @level >= 2 && p[1] != 1
  end
end
