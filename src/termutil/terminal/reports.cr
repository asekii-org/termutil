class TermUtil::Terminal
  # Firmware version DA2 reports.
  private VERSION_ID = 10

  # ---- reply framing (7- or 8-bit C1 as S7C1T/S8C1T chose)

  private def csi_reply(& : IO ->) : Nil
    @c1 ? @output.write_byte(0x9b_u8) : @output << "\e["
    yield @output
  end

  private def dcs_reply(& : IO ->) : Nil
    @c1 ? @output.write_byte(0x90_u8) : @output << "\eP"
    yield @output
    @c1 ? @output.write_byte(0x9c_u8) : @output << "\e\\"
  end

  # ---- device attributes

  private def da1(p : VT::Params) : Nil
    return unless p[0] == 0
    csi_reply do |io|
      if @level == 1
        io << "?1;2c"
      else
        io << '?' << 60 + @level << ";1;4;6;9;15;17;21;22;28c"
      end
    end
  end

  private def da2(p : VT::Params) : Nil
    return unless p[0] == 0
    csi_reply { |io| io << ">61;" << VERSION_ID << ";0c" }
  end

  private def da3(p : VT::Params) : Nil
    return unless p[0] == 0
    dcs_reply { |io| io << "!|00000000" }
  end

  # ---- status reports

  private def dsr(p : VT::Params) : Nil
    case p[0]
    when 5 then csi_reply { |io| io << "0n" }
    when 6
      row, col = report_position
      csi_reply { |io| io << row << ';' << col << 'R' }
    end
  end

  private def decdsr(p : VT::Params) : Nil
    case p[0]
    when 6
      row, col = report_position
      csi_reply { |io| io << '?' << row << ';' << col << ';' << @page + 1 << 'R' }
    when 15     then csi_reply { |io| io << "?13n" }
    when 25     then csi_reply { |io| io << "?20n" }
    when 26     then csi_reply { |io| io << "?27;1;0;0n" }
    when 53, 55 then csi_reply { |io| io << "?50n" } # no locator
    when 56     then csi_reply { |io| io << "?57;0n" }
    when 62     then csi_reply { |io| io << "0*{" }
    when 63     then dcs_reply { |io| io << p[1] << "!~0000" }
    when 75     then csi_reply { |io| io << "?70n" }
    when 85     then csi_reply { |io| io << "?83n" }
    when 996    then color_scheme_report
    when 998    then visibility_report
    end
  end

  # ---- unsolicited reports (modes 2031, 2033, 2048)

  @visible = true
  @dark : Bool? = nil

  # Tells the terminal whether its window can be seen; programs that set
  # mode 2033 are told when it changes.
  def visible(visible : Bool) : Nil
    return if visible == @visible
    @visible = visible
    visibility_report if @modes[Mode::VisibilityReports]
  end

  # Returns whether the background color is dark, the color scheme
  # reported to programs.
  def dark? : Bool
    r, g, b = @colors[Palette::BACKGROUND]
    r.to_i * 299 + g.to_i * 587 + b.to_i * 114 < 128_000
  end

  # Tells programs that set mode 2031 the color scheme when it went from
  # dark to light or back; call it after changing `Colors#set_default`.
  def color_scheme_changed : Nil
    dark = dark?
    return if dark == @dark
    @dark = dark
    color_scheme_report if @modes[Mode::ColorSchemeReports]
  end

  private def color_scheme_report : Nil
    @dark = dark?
    csi_reply { |io| io << "?997;" << (@dark ? 1 : 2) << 'n' }
  end

  private def visibility_report : Nil
    csi_reply { |io| io << "?999;" << (@visible ? 1 : 2) << 'n' }
  end

  # `CSI 48 ; rows ; cols ; height ; width t`, sizes in cells and pixels.
  private def size_report : Nil
    w, h = cell_pixels
    csi_reply { |io| io << "48;" << rows << ';' << cols << ';' << rows * h << ';' << cols * w << 't' }
  end

  # The cursor's row and column from 1, relative to the margins in origin mode.
  private def report_position : {Int32, Int32}
    c = @screen.cursor
    if @modes[Mode::Origin]
      {c.y - @screen.top + 1, c.x - @screen.left + 1}
    else
      {c.y + 1, c.x + 1}
    end
  end

  # ---- mode reports

  private def decrqm(p : VT::Params) : Nil
    mode_report(p[0], false)
  end

  private def decrqm_dec(p : VT::Params) : Nil
    mode_report(p[0], true)
  end

  private def mode_report(n : Int32, dec : Bool) : Nil
    state = if dec && n.in?(47, 1047, 1049)
              @modes[Mode::AltScreen] ? 1 : 2
            elsif dec && n == 1048
              2
            elsif dec && n == 2027 # grapheme clusters: always on
              3
            elsif mode = Modes.find(n, dec)
              on = @modes[mode]
              FIXED_MODES.includes?(mode) ? (on ? 3 : 4) : (on ? 1 : 2)
            else
              0
            end
    csi_reply { |io| io << (dec ? "?" : "") << n << ';' << state << "$y" }
  end

  # ---- DECRQSS

  private def request_setting(data : String) : Nil
    s = @screen
    text = case data
           when "m"   then String.build { |io| sgr_params(io, s.pen) } + "m"
           when "r"   then "#{s.top + 1};#{s.bottom + 1}r"
           when "s"   then "#{s.lr_margins[0] + 1};#{s.lr_margins[1] + 1}s"
           when "\"p" then "#{60 + @level};#{@c1 ? 0 : 1}\"p"
           when "\"q" then "#{s.cursor.guarded? ? 1 : 0}\"q"
           when " q"  then "#{@cursor_style} q"
           when " p"  then "#{@scroll_speed} p"
           when "t"   then "#{Math.max(rows, 24)}t"
           when "$|"  then "#{cols}$|"
           when "*|"  then "#{rows}*|"
           when "$}"  then "#{@on_status ? 1 : 0}$}"
           when "$~"  then "#{@status_type}$~"
           when "*x"  then "#{@stream_attrs ? 1 : 2}*x"
           end
    dcs_reply { |io| text ? (io << "1$r" << text) : (io << "0$r") }
  end

  # ---- presentation state (DECRQPSR, DECRSPS)

  private def decrqpsr(p : VT::Params) : Nil
    case p[0]
    when 1 then dcs_reply { |io| io << "1$u"; cursor_information(io) }
    when 2 then dcs_reply { |io| io << "2$u"; @screen.tab_stops.join(io, '/') { |t, o| o << t + 1 } }
    end
  end

  # DECCIR: position, page, rendition, protection, flags and character sets.
  private def cursor_information(io : IO) : Nil
    c = @screen.cursor
    a = c.pen.attr
    rend = 0x40
    rend |= 1 if a.bold?
    rend |= 2 if a.underline?
    rend |= 4 if a.blink?
    rend |= 8 if a.reverse?
    flags = 0x40
    flags |= 1 if @modes[Mode::Origin]
    flags |= 2 if c.charsets.single == 2
    flags |= 4 if c.charsets.single == 3
    flags |= 8 if c.pending?
    size96 = 0x40
    4.times { |g| size96 |= 1 << g if c.charsets[g].set96? }
    io << c.y + 1 << ';' << c.x + 1 << ';' << @page + 1 << ';'
    io << rend.unsafe_chr << ';' << (c.guarded? ? 'A' : '@') << ';' << flags.unsafe_chr << ';'
    io << c.charsets.gl << ';' << c.charsets.gr << ';' << size96.unsafe_chr << ';'
    4.times { |g| io << Charsets::DESIGNATION[c.charsets[g]] }
  end

  private def restore_state(kind : Int32, data : String) : Nil
    case kind
    when 1 then restore_cursor_information(data)
    when 2
      stops = data.split('/').compact_map(&.to_i?).map(&.-(1))
      @screen.tab_stops = stops
    end
  end

  private def restore_cursor_information(data : String) : Nil
    parts = data.split(';')
    return if parts.size < 10
    row = parts[0].to_i? || 1
    col = parts[1].to_i? || 1
    go_page((parts[2].to_i? || 1) - 1, home: false)
    s = @screen
    c = s.cursor
    rend = parts[3][0]?.try(&.ord) || 0x40
    attr = c.pen.attr & ~(Attr::Bold | Attr::UL_MASK | Attr::Blink | Attr::Reverse)
    attr |= Attr::Bold if rend & 1 != 0
    attr |= Attr::Underline if rend & 2 != 0
    attr |= Attr::Blink if rend & 4 != 0
    attr |= Attr::Reverse if rend & 8 != 0
    flags = parts[5][0]?.try(&.ord) || 0x40
    @modes[Mode::Origin] = flags & 1 != 0
    cs = CharsetState.new
    cs.gl = (parts[6].to_i? || 0).clamp(0, 3)
    cs.gr = (parts[7].to_i? || 2).clamp(0, 3)
    cs.single = flags & 2 != 0 ? 2 : flags & 4 != 0 ? 3 : -1
    size96 = parts[8][0]?.try(&.ord) || 0x40
    desig = parts[9]
    4.times do |g|
      key = 0
      if desig.starts_with?('%') || desig.starts_with?('"')
        key = desig[0].ord << 8
        desig = desig[1..]
      end
      break if desig.empty?
      key |= desig[0].ord
      desig = desig[1..]
      table = size96 & (1 << g) != 0 ? Charsets::DESIGNATE_96 : Charsets::DESIGNATE_94
      cs[g] = table[key]? || Charset::ASCII
    end
    c.charsets = cs
    c.guarded = (parts[4][0]?.try(&.ord) || 0x40) & 1 != 0
    s.cursor = c
    s.pen = s.pen.copy_with(attr: attr)
    s.move_to(col - 1 - (@modes[Mode::Origin] ? s.left : 0), row - 1 - (@modes[Mode::Origin] ? s.top : 0))
    if flags & 8 != 0
      c = s.cursor
      c.pending = true
      s.cursor = c
    end
  end

  # ---- terminal state (DECRQTSR): the color table only

  private def decrqtsr(p : VT::Params) : Nil
    case p[0]
    when 1 then dcs_reply { |io| io << "1$s" }
    when 2
      hls = p[1] == 1
      dcs_reply do |io|
        io << "2$s"
        16.times do |i|
          r, g, b = @colors[i.to_u32]
          io << '/' if i > 0
          if hls
            h, l, s = hls_of(r, g, b)
            io << i << ";1;" << h << ';' << l << ';' << s
          else
            io << i << ";2;" << pct(r) << ';' << pct(g) << ';' << pct(b)
          end
        end
      end
    end
  end

  private def pct(v : UInt8) : Int32
    (v.to_i * 100 + 127) // 255
  end

  # Hue (0-360, blue at 0 as DEC counts), lightness and saturation (0-100).
  private def hls_of(r : UInt8, g : UInt8, b : UInt8) : {Int32, Int32, Int32}
    rf, gf, bf = r / 255.0, g / 255.0, b / 255.0
    max = {rf, gf, bf}.max
    min = {rf, gf, bf}.min
    l = (max + min) / 2
    return {0, (l * 100).round.to_i, 0} if max == min
    d = max - min
    s = l > 0.5 ? d / (2 - max - min) : d / (max + min)
    h = if max == rf
          (gf - bf) / d + (gf < bf ? 6 : 0)
        elsif max == gf
          (bf - rf) / d + 2
        else
          (rf - gf) / d + 4
        end
    hue = ((h * 60).round.to_i + 120) % 360
    {hue, (l * 100).round.to_i, (s * 100).round.to_i}
  end

  # ---- checksum (DECRQCRA)

  # How DECRQCRA sums (XTCHECKSUM); xterm's bits.
  @[Flags]
  private enum ChecksumExt
    # Report the sum, not its negation.
    Positive
    # Leave out the video attributes.
    NoAttributes
    # Count blank cells; termutil always does.
    NoTrim
    # Count cells never written; termutil always does.
    Drawn
    # Count whole code points and combining marks, not their low 8 bits.
    Wide
  end

  @checksum_ext = ChecksumExt::None

  private def xtchecksum(p : VT::Params) : Nil
    @checksum_ext = ChecksumExt.new(p[0] & 0x1f)
  end

  private def decrqcra(p : VT::Params) : Nil
    id = p[0]
    screen = page_for(p[1, 1])
    ext = @checksum_ext
    sum = 0
    if area = rect(p, 2, screen)
      t, l, b, r = area
      (t..b).each do |y|
        (l..r).each do |x|
          cell = screen.cell(x, y)
          next if cell.attr.wdummy?
          sum += checksum_text(cell, ext.wide?)
          next if ext.no_attributes?
          a = cell.attr
          sum += 0x10 if a.reverse?
          sum += 0x20 if a.underline?
          sum += 0x40 if a.blink?
          sum += 0x80 if a.bold?
          sum += 0x04 if a.protected?
        end
      end
    end
    sum = -sum unless ext.positive?
    dcs_reply { |io| io << id << "!~"; (sum & 0xffff).to_s(io, 16, upcase: true, precision: 4) }
  end

  # The text part of *cell*'s checksum: the low 8 bits of its first code
  # point, or with *wide* every code point of its cluster.
  private def checksum_text(cell : TermUtil::Cell, wide : Bool) : Int32
    return 0x20 if cell.rune == 0
    return (cell.rune & 0xff).to_i unless wide
    cluster = cell.cluster || return cell.rune.to_i
    cluster.each_char.sum(&.ord)
  end

  # XTREPORTSGR: the SGR attributes every cell of the rectangle shares, as
  # `CSI Ps m`.
  private def xtreportsgr(p : VT::Params) : Nil
    return unless area = rect(p, 0)
    t, l, b, r = area
    first = @screen.cell(l, t)
    attr = first.attr & Attr::SGR_RESET
    ul = first.attr.underline_style
    fg, bg, ul_color, overline = first.fg, first.bg, first.ul_color, first.overline
    (t..b).each do |y|
      (l..r).each do |x|
        cell = @screen.cell(x, y)
        attr &= cell.attr
        ul = UnderlineStyle::None unless cell.attr.underline_style == ul
        fg = Palette::FOREGROUND unless cell.fg == fg
        bg = Palette::BACKGROUND unless cell.bg == bg
        ul_color = Palette::UNSET unless cell.ul_color == ul_color
        overline &&= cell.overline
      end
    end
    style = Style.new(fg, bg, ul_color, attr.with_underline(ul), overline)
    csi_reply { |io| sgr_params(io, style); io << 'm' }
  end

  # ---- other reports

  private def decrqde(p : VT::Params) : Nil
    csi_reply { |io| io << rows << ';' << cols << ";1;1;" << @page + 1 << "\"w" }
  end

  private def decrqupss(p : VT::Params) : Nil
    dcs_reply do |io|
      io << (@upss.set96? ? 1 : 0) << "!u" << Charsets::DESIGNATION[@upss]
    end
  end

  private def user_supplemental(kind : Int32, data : String) : Nil
    key = data.size == 2 ? (data[0].ord << 8) | data[1].ord : data[0]?.try(&.ord) || return
    set = kind == 1 ? Charsets::DESIGNATE_96[key]? : Charsets::DESIGNATE_94[key]?
    @upss = set if set
  end

  # DECUDK: user-defined keys, `key/hex;key/hex`.
  private def user_keys(p : VT::Params, data : String) : Nil
    @udk.clear if p[0] == 0
    data.split(';').each do |entry|
      key, _, hex = entry.partition('/')
      next unless n = key.to_i?
      bytes = hex.hexbytes? || next
      @udk[n] = bytes
    end
  end
end
