class TermUtil::Terminal
  # The flag each SGR parameter turns on, and the flags each turns off.
  private SGR_ON = {1 => Attr::Bold, 2 => Attr::Faint, 3 => Attr::Italic, 5 => Attr::Blink, 6 => Attr::Blink,
                    7 => Attr::Reverse, 8 => Attr::Invisible, 9 => Attr::Struck}
  private SGR_OFF = {22 => Attr::Bold | Attr::Faint, 221 => Attr::Bold, 222 => Attr::Faint, 23 => Attr::Italic,
                     24 => Attr::UL_MASK, 25 => Attr::Blink, 27 => Attr::Reverse, 28 => Attr::Invisible, 29 => Attr::Struck}

  # The flags each XTPUSHSGR parameter saves; 30 and 31 save the colors.
  private SGR_SAVE = {1 => Attr::Bold, 2 => Attr::Faint, 3 => Attr::Italic, 4 => Attr::UL_MASK,
                      5 => Attr::Blink, 7 => Attr::Reverse, 8 => Attr::Invisible, 9 => Attr::Struck,
                      21 => Attr::UL_MASK}

  # The levels of the SGR stack, as in xterm; pushes past it are ignored.
  private SGR_LEVELS = 10

  # A pen pushed by XTPUSHSGR: the parts of *style* named by *attrs* and the
  # color flags are what a pop restores.
  private record SavedSgr, style : Style, attrs : Attr, fg : Bool, bg : Bool, ul : Bool, overline : Bool

  @sgr_stack = [] of SavedSgr

  # XTPUSHSGR (`CSI Pm # {`, also `# p`): saves the pen, or with parameters
  # only the parts they name (1 2 3 4 5 7 8 9 21, 30 foreground, 31
  # background; 4 and 21 the underline and its color).
  private def xtpushsgr(p : VT::Params) : Nil
    return if @sgr_stack.size >= SGR_LEVELS
    pen = @screen.pen
    if p.empty?
      @sgr_stack << SavedSgr.new(pen, Attr::SGR_RESET, true, true, true, true)
      return
    end
    attrs = Attr::None
    fg = bg = false
    p.size.times do |i|
      case n = p.raw(i) || 0
      when 30 then fg = true
      when 31 then bg = true
      else         SGR_SAVE[n]?.try { |f| attrs |= f }
      end
    end
    @sgr_stack << SavedSgr.new(pen, attrs, fg, bg, attrs.underline?, false)
  end

  # XTPOPSGR (`CSI # }`, also `# q`): restores what the last push saved.
  private def xtpopsgr(p : VT::Params) : Nil
    return unless s = @sgr_stack.pop?
    pen = @screen.pen
    saved = s.style
    pen = pen.copy_with(attr: (pen.attr & ~s.attrs) | (saved.attr & s.attrs))
    pen = pen.copy_with(fg: saved.fg) if s.fg
    pen = pen.copy_with(bg: saved.bg) if s.bg
    pen = pen.copy_with(ul: saved.ul) if s.ul
    pen = pen.copy_with(overline: saved.overline) if s.overline
    @screen.pen = pen
  end

  # SGR: the rendition of the text written next.
  private def sgr(p : VT::Params) : Nil
    style = @screen.pen
    if p.empty?
      @screen.pen = Style::DEFAULT
      return
    end
    i = 0
    while i < p.size
      subs = 0
      while p.sub?(i + subs + 1)
        subs += 1
      end
      step = subs + 1
      n = p.raw(i) || 0
      case n
      when 0 then style = Style::DEFAULT
      when 4
        kind = subs > 0 ? (p.raw(i + 1) || 1) : 1
        kind = 1 unless 0 <= kind <= 5
        style = style.copy_with(attr: style.attr.with_underline(UnderlineStyle.new(kind.to_u8)))
      when 21       then style = style.copy_with(attr: style.attr.with_underline(UnderlineStyle::Double))
      when 30..37   then style = style.copy_with(fg: (n - 30).to_u32)
      when 39       then style = style.copy_with(fg: Palette::FOREGROUND)
      when 40..47   then style = style.copy_with(bg: (n - 40).to_u32)
      when 49       then style = style.copy_with(bg: Palette::BACKGROUND)
      when 53       then style = style.copy_with(overline: true)
      when 55       then style = style.copy_with(overline: false)
      when 59       then style = style.copy_with(ul: Palette::UNSET)
      when 90..97   then style = style.copy_with(fg: (n - 90 + 8).to_u32)
      when 100..107 then style = style.copy_with(bg: (n - 100 + 8).to_u32)
      when 38, 48, 58
        color, used = extended_color(p, i, subs)
        # Colors given with `;` take the parameters after them.
        step = used + 1 if subs == 0
        if color
          style = case n
                  when 38 then style.copy_with(fg: color)
                  when 48 then style.copy_with(bg: color)
                  else         style.copy_with(ul: color)
                  end
        end
      else
        if f = SGR_ON[n]?
          style = style.copy_with(attr: style.attr | f)
        elsif f = SGR_OFF[n]?
          style = style.copy_with(attr: style.attr & ~f)
        end
      end
      i += step
    end
    @screen.pen = style
  end

  # The color of the 38, 48 or 58 at *i*: `5;n`, `2;r;g;b` or the same
  # with colons (`2::r:g:b` with a color space id). Returns it (nil when
  # invalid) and the parameters it took after *i*.
  private def extended_color(p : VT::Params, i : Int32, subs : Int32) : {UInt32?, Int32}
    o = i + 2
    case p.raw(i + 1)
    when 5
      idx = p.raw(o)
      {idx && idx <= 255 ? idx.to_u32 : nil, subs > 0 ? subs : 2}
    when 2
      # With colons and four or more values the first is a color space id.
      o += 1 if subs >= 5
      r = p.raw(o) || 0
      g = p.raw(o + 1) || 0
      b = p.raw(o + 2) || 0
      {r <= 255 && g <= 255 && b <= 255 ? TrueColor.pack(r, g, b) : nil, subs > 0 ? subs : 4}
    else
      {nil, subs > 0 ? subs : 1}
    end
  end

  # Writes the SGR parameters of *style* (DECRQSS).
  protected def sgr_params(io : IO, style : Style) : Nil
    io << '0'
    a = style.attr
    io << ";1" if a.bold?
    io << ";2" if a.faint?
    io << ";3" if a.italic?
    case a.underline_style
    when .none?
    when .single? then io << ";4"
    when .double? then io << ";21"
    else               io << ";4:" << a.underline_style.value
    end
    io << ";5" if a.blink?
    io << ";7" if a.reverse?
    io << ";8" if a.invisible?
    io << ";9" if a.struck?
    io << ";53" if style.overline
    sgr_color(io, style.fg, 30, 38) unless style.fg == Palette::FOREGROUND
    sgr_color(io, style.bg, 40, 48) unless style.bg == Palette::BACKGROUND
    sgr_color(io, style.ul, -1, 58) unless style.ul == Palette::UNSET
  end

  private def sgr_color(io : IO, c : UInt32, base : Int32, ext : Int32) : Nil
    if TrueColor.true?(c)
      io << ';' << ext << ":2::" << ((c >> 16) & 0xff) << ':' << ((c >> 8) & 0xff) << ':' << (c & 0xff)
    elsif c < 8 && base > 0
      io << ';' << base + c
    elsif c < 16 && base > 0
      io << ';' << base + 60 + c - 8
    else
      io << ';' << ext << ":5:" << c
    end
  end
end
