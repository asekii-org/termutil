require "./images"

class TermUtil::Terminal
  # :nodoc:
  # Decodes sixel data (the body of `DCS P1 ; P2 ; P3 q … ST`) into RGBA.
  # Two passes: the first finds the extent, the second paints. Pixels take
  # the color their register has when written, registers start with the
  # VT340 palette (or keep the shared registers' colors), and pixels never written stay transparent (or the
  # background with P2 0 or 2).
  struct SixelDecoder
    # The widest and highest image decoded.
    MAX_SIDE  = 10_000
    REGISTERS =   1024

    # VT340 default registers as RGB percentages.
    private VT340 = {
      {0, 0, 0}, {20, 20, 80}, {80, 13, 13}, {20, 80, 20},
      {80, 20, 80}, {20, 80, 80}, {80, 80, 20}, {53, 53, 53},
      {26, 26, 26}, {33, 33, 60}, {60, 26, 26}, {33, 60, 33},
      {60, 33, 60}, {33, 60, 60}, {60, 60, 33}, {80, 80, 80},
    }

    @width = 0
    @height = 0

    # Decodes *data* with its own registers, or with *shared* ones that
    # keep the colors it sets.
    def initialize(@data : Bytes, @shared : Slice(UInt32)? = nil)
      @palette = shared || Slice(UInt32).new(REGISTERS)
    end

    # Returns fresh registers holding the default colors.
    def self.registers : Slice(UInt32)
      regs = Slice(UInt32).new(REGISTERS)
      fill_defaults(regs)
      regs
    end

    protected def self.fill_defaults(regs : Slice(UInt32)) : Nil
      regs.fill(0xff000000_u32)
      VT340.each_with_index { |(r, g, b), i| regs[i] = rgba(pct(r), pct(g), pct(b)) }
    end

    # Returns width, height and pixels, nil when empty or too large.
    def decode(background : UInt32?) : {Int32, Int32, Bytes}?
      start = @shared.try(&.dup)
      reset_palette unless start
      scan(nil, 0)
      w = @width
      h = @height
      return nil if w == 0 || h == 0 || w > MAX_SIDE || h > MAX_SIDE
      return nil if w.to_i64 * h * 4 > Graphics::LIMIT
      rgba = Bytes.new(w * h * 4)
      background.try { |bg| pixels(rgba).fill(bg) }
      start ? @palette.copy_from(start) : reset_palette
      scan(rgba, w)
      {w, h, rgba}
    end

    # Packs *r*, *g*, *b* (0-255) into an RGBA pixel as stored in memory.
    def self.rgba(r : Int32, g : Int32, b : Int32) : UInt32
      0xff000000_u32 | (b.to_u32 << 16) | (g.to_u32 << 8) | r.to_u32
    end

    private def pixels(rgba : Bytes) : Slice(UInt32)
      Slice.new(rgba.to_unsafe.as(UInt32*), rgba.size // 4)
    end

    private def reset_palette : Nil
      SixelDecoder.fill_defaults(@palette)
    end

    protected def self.pct(v : Int32) : Int32
      (v.clamp(0, 100) * 255 + 50) // 100
    end

    # Walks the data: paints into *rgba* (*w* pixels a row) when given,
    # else records the extent.
    private def scan(rgba : Bytes?, w : Int32) : Nil
      px = rgba.try { |bytes| pixels(bytes) }
      data = @data
      n = data.size
      i = 0
      x = 0
      y = 0
      color = @palette[0]
      while i < n
        c = data[i]
        i += 1
        case c
        when 0x3f..0x7e
          sixel(px, w, x, y, c - 0x3f, 1, color)
          x += 1
        when '!'.ord
          count, i = number(i)
          break if i >= n
          c = data[i]
          i += 1
          if 0x3f <= c <= 0x7e
            count = Math.max(count, 1)
            sixel(px, w, x, y, c - 0x3f, count, color)
            x += count
          end
        when '$'.ord
          x = 0
        when '-'.ord
          x = 0
          y += 6
        when '#'.ord
          args, na, i = params(i)
          reg = args[0].clamp(0, REGISTERS - 1)
          if na >= 5
            case args[1]
            when 1 then @palette[reg] = hls(args[2], args[3], args[4])
            when 2 then @palette[reg] = SixelDecoder.rgba(SixelDecoder.pct(args[2]), SixelDecoder.pct(args[3]), SixelDecoder.pct(args[4]))
            end
          end
          color = @palette[reg]
        when '"'.ord
          args, na, i = params(i)
          if px.nil?
            @width = Math.max(@width, Math.min(args[2], MAX_SIDE + 1)) if na >= 3
            @height = Math.max(@height, Math.min(args[3], MAX_SIDE + 1)) if na >= 4
          end
        end
        return if px.nil? && (@width > MAX_SIDE || @height > MAX_SIDE)
      end
    end

    # Paints *count* columns of sixel *bits* at *x*, *y*, or records them.
    private def sixel(px : Slice(UInt32)?, w : Int32, x : Int32, y : Int32, bits : UInt8, count : Int32,
                      color : UInt32) : Nil
      return if bits == 0
      unless px
        @width = Math.max(@width, Math.min(x + count, MAX_SIDE + 1))
        top = 7 - bits.leading_zeros_count
        @height = Math.max(@height, Math.min(y + top + 1, MAX_SIDE + 1))
        return
      end
      h = px.size // w
      6.times do |b|
        next if bits & (1 << b) == 0
        row = y + b
        break if row >= h
        base = row * w
        x.upto(Math.min(x + count, w) - 1) { |col| px.to_unsafe[base + col] = color }
      end
    end

    private def number(i : Int32) : {Int32, Int32}
      v = 0
      while i < @data.size && '0'.ord <= @data[i] <= '9'.ord
        v = Math.min(v * 10 + (@data[i] - '0'.ord), 1_000_000)
        i += 1
      end
      {v, i}
    end

    # Up to five `;`-separated numbers at *i*, how many there were and the
    # next index.
    private def params(i : Int32) : {StaticArray(Int32, 5), Int32, Int32}
      args = StaticArray(Int32, 5).new(0)
      count = 0
      loop do
        v, i = number(i)
        args[count] = v if count < 5
        count += 1
        break unless i < @data.size && @data[i] == ';'.ord
        i += 1
      end
      {args, count, i}
    end

    # DEC HLS (hue in degrees with blue at 0, lightness and saturation in
    # percent) as RGBA.
    private def hls(h : Int32, l : Int32, s : Int32) : UInt32
      hue = ((h + 240) % 360) / 360.0
      lf = l.clamp(0, 100) / 100.0
      sf = s.clamp(0, 100) / 100.0
      if sf == 0
        v = (lf * 255).round.to_i
        return SixelDecoder.rgba(v, v, v)
      end
      q = lf < 0.5 ? lf * (1 + sf) : lf + sf - lf * sf
      p = 2 * lf - q
      SixelDecoder.rgba(channel(p, q, hue + 1/3.0), channel(p, q, hue), channel(p, q, hue - 1/3.0))
    end

    private def channel(p : Float64, q : Float64, t : Float64) : Int32
      t += 1 if t < 0
      t -= 1 if t > 1
      v = if t < 1/6.0
            p + (q - p) * 6 * t
          elsif t < 0.5
            q
          elsif t < 2/3.0
            p + (q - p) * (2/3.0 - t) * 6
          else
            p
          end
      (v * 255).round.to_i.clamp(0, 255)
    end
  end

  # The registers images share while mode 1070 is reset; nil until one
  # needs them.
  @sixel_registers : Slice(UInt32)? = nil

  # Draws the sixel image of a `DCS P1 ; P2 ; P3 q` with *p2* (1: unset
  # pixels stay transparent).
  private def sixel_image(p2 : Int32, data : Bytes) : Nil
    bg = if p2 == 1
           nil
         else
           r, g, b = @colors[Palette::BACKGROUND]
           SixelDecoder.rgba(r.to_i, g.to_i, b.to_i)
         end
    shared = @sixel_registers ||= SixelDecoder.registers unless @modes[Mode::SixelPrivateColors]
    return unless decoded = SixelDecoder.new(data, shared).decode(bg)
    w, h, pixels = decoded
    image = Image.new(0_u32, 0_u32, w, h, pixels)
    @graphics.add(image)
    if @modes[Mode::SixelDisplay]
      saved = @screen.cursor
      @screen.move_to(0, 0)
      place_image(image, still: true)
      @screen.cursor = saved
    else
      start = @screen.cursor.x - (@modes[Mode::Origin] ? @screen.left : 0)
      p = place_image(image, still: true)
      if @modes[Mode::SixelCursorRight]
        (p.rows - 1).times { @screen.index }
        @screen.column_to(start + p.cols)
      else
        p.rows.times { @screen.index }
        @screen.column_to(start)
      end
    end
  end

  # XTSMGRAPHICS: `CSI ? item ; action ; value S`; reports the sixel
  # registers (1) and the largest image (2).
  private def xtsmgraphics(p : VT::Params) : Nil
    item = p[0]
    action = p[1]
    case item
    when 1
      csi_reply { |io| io << '?' << item << ";0;" << SixelDecoder::REGISTERS << 'S' } if action.in?(1, 2, 4)
    when 2
      cw, ch = @cell_pixels
      csi_reply { |io| io << '?' << item << ";0;" << cols * cw << ';' << rows * ch << 'S' } if action.in?(1, 2, 4)
    else
      csi_reply { |io| io << '?' << item << ";1;0S" }
    end
  end
end
