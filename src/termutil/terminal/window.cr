class TermUtil::Terminal
  # What a program asks of the window (`Event::WindowOp`).
  enum WindowAction
    # Shows the window again after iconifying (XTWINOPS 1).
    Deiconify
    # XTWINOPS 2.
    Iconify
    # Raises the window to the front (XTWINOPS 5).
    Raise
    # Lowers the window to the back (XTWINOPS 6).
    Lower
    # Draws the window again (XTWINOPS 7).
    Refresh
    # Undoes a maximize (XTWINOPS 9 ; 0).
    Restore
    # XTWINOPS 9 ; 1.
    Maximize
    # XTWINOPS 9 ; 2.
    MaximizeVertically
    # XTWINOPS 9 ; 3.
    MaximizeHorizontally
    # Leaves full screen (XTWINOPS 10 ; 0).
    FullscreenOff
    # Goes full screen (XTWINOPS 10 ; 1).
    FullscreenOn
    # XTWINOPS 10 ; 2.
    FullscreenToggle
    # Raises the window and gives it the focus (OSC 1337 StealFocus).
    Focus
  end

  # Returns whether the window is iconified, as XTWINOPS 11 reports it;
  # the embedder sets it.
  property? iconified = false

  # Returns the window's position on the screen in pixels, as XTWINOPS 13
  # reports it; the embedder sets it.
  property window_position : {Int32, Int32} = {0, 0}

  # Returns the screen's width and height in pixels, as XTWINOPS 15 and 19
  # report them; nil (unknown) reports the text area. The embedder sets it.
  property screen_pixels : {Int32, Int32}? = nil

  # The title modes (XTSMTITLE): titles set and reported in hex, in UTF-8
  # (Latin-1 otherwise).
  @[Flags]
  private enum TitleModes
    SetHex
    QueryHex
    SetUtf8
    QueryUtf8

    DEFAULT = SetUtf8 | QueryUtf8
  end

  @title_modes = TitleModes::DEFAULT
  # The title stack (XTWINOPS 22 and 23): title and icon title, nil when
  # not saved.
  @titles = [] of {String?, String?}

  private TITLE_STACK = 10

  private WINDOW_ACTIONS = {1 => WindowAction::Deiconify, 2 => WindowAction::Iconify, 5 => WindowAction::Raise,
                            6 => WindowAction::Lower, 7 => WindowAction::Refresh}
  private MAXIMIZE = {WindowAction::Restore, WindowAction::Maximize, WindowAction::MaximizeVertically,
                      WindowAction::MaximizeHorizontally}
  private FULLSCREEN = {WindowAction::FullscreenOff, WindowAction::FullscreenOn, WindowAction::FullscreenToggle}

  # XTWINOPS; 24 and above is DECSLPP.
  private def window_ops(p : VT::Params) : Nil
    cw, ch = @cell_pixels
    case op = p[0]
    when 1, 2, 5, 6, 7 then @events << Event::WindowOp.new(WINDOW_ACTIONS[op])
    when 3             then @events << Event::WindowMove.new(p[1], p[2])
    when 4             then window_resize(p, cw, ch)
    when 8             then window_resize(p, 1, 1)
    when 9             then MAXIMIZE[p[1]]?.try { |a| @events << Event::WindowOp.new(a) }
    when 10            then FULLSCREEN[p[1]]?.try { |a| @events << Event::WindowOp.new(a) }
    when 11            then csi_reply { |io| io << (@iconified ? 2 : 1) << 't' }
    when 13
      x, y = @window_position
      csi_reply { |io| io << "3;" << (x & 0xffff) << ';' << (y & 0xffff) << 't' }
    when 14 then csi_reply { |io| io << "4;" << rows * ch << ';' << cols * cw << 't' }
    when 15
      w, h = screen_pixels || {cols * cw, rows * ch}
      csi_reply { |io| io << "5;" << h << ';' << w << 't' }
    when 16 then csi_reply { |io| io << "6;" << ch << ';' << cw << 't' }
    when 18 then csi_reply { |io| io << "8;" << rows << ';' << cols << 't' }
    when 19
      w, h = screen_pixels.try { |(sw, sh)| {sw // Math.max(cw, 1), sh // Math.max(ch, 1)} } || {cols, rows}
      csi_reply { |io| io << "9;" << h << ';' << w << 't' }
    when 20 then title_report('L', @icon_title)
    when 21 then title_report('l', @title)
    when 22 then push_titles(p[1])
    when 23 then pop_titles(p[1])
    else
      @events << Event::Resize.new(nil, op) if op >= 24
    end
  end

  # XTWINOPS 4 (pixels, *cw* x *ch* a cell) and 8 (cells): an omitted
  # size keeps that dimension, 0 asks for the screen's.
  private def window_resize(p : VT::Params, cw : Int32, ch : Int32) : Nil
    screen = screen_pixels
    cell_w, cell_h = @cell_pixels
    rows = resize_cells(p, 1, ch, screen.try { |s| s[1] // Math.max(cell_h, 1) })
    cols = resize_cells(p, 2, cw, screen.try { |s| s[0] // Math.max(cell_w, 1) })
    @events << Event::Resize.new(cols, rows) if cols || rows
  end

  private def resize_cells(p : VT::Params, i : Int32, unit : Int32, whole : Int32?) : Int32?
    return nil unless p.given?(i)
    v = p.raw(i) || 0
    v == 0 ? whole : Math.max(v // Math.max(unit, 1), 1)
  end

  # XTWINOPS 22: saves the title and the icon title (*which* 0), the icon
  # title (1) or the title (2).
  private def push_titles(which : Int32) : Nil
    @titles << {which == 1 ? nil : @title, which == 2 ? nil : @icon_title}
    @titles.shift if @titles.size > TITLE_STACK
  end

  # XTWINOPS 23: restores what *which* names, as for `#push_titles`.
  private def pop_titles(which : Int32) : Nil
    return unless saved = @titles.pop?
    title, icon = saved
    title.try { |t| set_title(t) unless which == 1 || t == @title }
    icon.try { |t| set_icon(t) unless which == 2 || t == @icon_title }
  end

  # XTWINOPS 20 (`L`, icon title) and 21 (`l`, title), when
  # `Options#report_titles` allows.
  private def title_report(kind : Char, text : String) : Nil
    return unless @options.report_titles
    bytes = @title_modes.query_utf8? ? text.to_slice : latin1(text)
    osc_reply(false) do |io|
      io << kind
      if @title_modes.query_hex?
        bytes.each { |b| b.to_s(io, 16, precision: 2, upcase: true) }
      else
        io.write(bytes)
      end
    end
  end

  # *text* in Latin-1; other characters and C1 controls become `?`.
  private def latin1(text : String) : Bytes
    bytes = Bytes.new(text.size)
    text.each_char_with_index do |c, i|
      v = c.ord
      bytes[i] = v <= 0xff && !(0x80 <= v <= 0x9f) ? v.to_u8 : '?'.ord.to_u8
    end
    bytes
  end

  # The text of an OSC 0, 1 or 2 as the title modes read it; nil when the
  # hex is not valid.
  private def title_text(arg : String) : String?
    bytes = arg.to_slice
    if @title_modes.set_hex?
      bytes = arg.hexbytes? || return
    end
    return String.new(bytes).scrub if @title_modes.set_utf8?
    String.build(bytes.size) { |io| bytes.each { |b| io << b.unsafe_chr } }
  end

  # XTSMTITLE: turns title modes on, all back to their defaults without
  # parameters.
  private def xtsmtitle(p : VT::Params) : Nil
    return @title_modes = TitleModes::DEFAULT if p.empty?
    p.each { |n| @title_modes |= TitleModes.new(1 << n) if 0 <= n <= 3 }
  end

  # XTRMTITLE: turns title modes off, all back to their defaults without
  # parameters.
  private def xtrmtitle(p : VT::Params) : Nil
    return @title_modes = TitleModes::DEFAULT if p.empty?
    p.each { |n| @title_modes &= ~TitleModes.new(1 << n) if 0 <= n <= 3 }
  end

  private def reset_window : Nil
    @title_modes = TitleModes::DEFAULT
    @titles.clear
  end
end
