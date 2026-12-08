require "./color_names"

module TermUtil
  # A 24-bit color packed into a cell color with bit 24 set.
  module TrueColor
    FLAG = 1_u32 << 24

    def self.pack(r : Int, g : Int, b : Int) : UInt32
      FLAG | (r.to_u32 << 16) | (g.to_u32 << 8) | b.to_u32
    end

    def self.true?(c : UInt32) : Bool
      c & FLAG != 0
    end

    def self.red16(c : UInt32) : UInt16
      ((c & 0xff0000) >> 8).to_u16
    end

    def self.green16(c : UInt32) : UInt16
      (c & 0xff00).to_u16
    end

    def self.blue16(c : UInt32) : UInt16
      ((c & 0xff) << 8).to_u16
    end
  end

  # Default colors, color specifications and color math. Indices: 0-15
  # named colors, 16-255 the xterm cube and grey ramp, 256+ extra colors.
  module Palette
    alias RGB = {UInt8, UInt8, UInt8}

    # Default colors 0-15.
    COLORS = [
      "#000000", "#cd0000", "#00cd00", "#cdcd00", "#0000ee", "#cd00cd", "#00cdcd", "#e5e5e5",
      "#7f7f7f", "#ff0000", "#00ff00", "#ffff00", "#5c5cff", "#ff00ff", "#00ffff", "#ffffff",
    ]

    # Indices of the extra colors.
    CURSOR               = 256_u32
    REVERSE_CURSOR       = 257_u32
    FOREGROUND           = 258_u32
    BACKGROUND           = 259_u32
    SELECTION_BACKGROUND = 260_u32
    SELECTION_FOREGROUND = 261_u32
    CURSOR_TEXT          = 262_u32
    # xterm's special colors (OSC 5 0-4): bold, underline, blink, reverse, italic.
    SPECIAL_BOLD      = 263_u32
    SPECIAL_UNDERLINE = 264_u32
    SPECIAL_BLINK     = 265_u32
    SPECIAL_REVERSE   = 266_u32
    SPECIAL_ITALIC    = 267_u32
    # The mouse pointer's colors (OSC 13, OSC 14).
    POINTER_FOREGROUND = 268_u32
    POINTER_BACKGROUND = 269_u32

    # Default extra colors, in index order; nil leaves a color unset.
    EXTRA_COLORS = ["#cccccc", "#555555", "#e5e5e5", "#000000", nil, nil, nil,
                    nil, nil, nil, nil, nil, nil, nil] of String?

    # How colors 16-255 are made.
    enum Generation
      # The xterm cube and grey ramp.
      Fixed
      # Generated from the theme, darkest to lightest on light themes too.
      Ordered
      # Generated from the theme, from the background to the foreground.
      Harmonious
    end

    # An unset entry in packed palettes.
    UNSET = 1_u32 << 31

    # Color *i* (16-255) of the xterm 6x6x6 cube and grey ramp.
    def self.cube(i : Int32) : RGB
      if i < 6 * 6 * 6 + 16
        {cube_level((i - 16) // 36 % 6), cube_level((i - 16) // 6 % 6), cube_level((i - 16) % 6)}
      else
        v = (8 + 10 * (i - (6 * 6 * 6 + 16))).to_u8
        {v, v, v}
      end
    end

    private def self.cube_level(x : Int32) : UInt8
      x == 0 ? 0_u8 : (0x37 + 0x28 * x).to_u8
    end

    # Parses `#rgb`..., `rgb:r/g/b`, `rgbi:r/g/b` (as XParseColor) and X
    # color names; *lenient* also strips blanks and takes bare hex digits.
    def self.parse(spec : String, lenient : Bool = false) : RGB?
      if lenient
        spec = spec.strip
        if (spec.size == 3 || spec.size == 6) && spec.each_char.all?(&.hex?)
          return ColorNames.parse(spec) || parse("##{spec}")
        end
      end
      if spec.starts_with?('#')
        hex = spec[1..]
        n = hex.size // 3
        return nil unless hex.size == 3 * n && 1 <= n <= 4
        r = hex_value(hex[0, n])
        g = hex_value(hex[n, n])
        b = hex_value(hex[2 * n, n])
        return nil unless r && g && b
        {high(r << (16 - 4 * n)), high(g << (16 - 4 * n)), high(b << (16 - 4 * n))}
      elsif spec.starts_with?("rgb:")
        parts = spec[4..].split('/')
        return nil unless parts.size == 3
        rgb = parts.map do |part|
          return nil unless 1 <= part.size <= 4
          v = hex_value(part) || return nil
          high((v.to_i64 * 0xffff // ((1_i64 << (4 * part.size)) - 1)).to_i32)
        end
        {rgb[0], rgb[1], rgb[2]}
      elsif spec.starts_with?("rgbi:")
        parts = spec[5..].split('/')
        return nil unless parts.size == 3
        rgb = parts.map do |part|
          v = part.to_f64?(whitespace: false, strict: true) || return nil
          return nil if v.nan?
          (v.clamp(0.0, 1.0) * 255.0).round.to_u8
        end
        {rgb[0], rgb[1], rgb[2]}
      else
        ColorNames.parse(spec)
      end
    end

    # *rgb* as `#rrggbb`.
    def self.to_hex(rgb : RGB) : String
      String.build(7) do |io|
        io << '#'
        {rgb[0], rgb[1], rgb[2]}.each { |c| io << (c < 16 ? "0" : "") << c.to_s(16) }
      end
    end

    # Packs *rgb* as 0xRRGGBB.
    def self.pack(rgb : RGB) : UInt32
      (rgb[0].to_u32 << 16) | (rgb[1].to_u32 << 8) | rgb[2]
    end

    # Unpacks 0xRRGGBB.
    def self.unpack(c : UInt32) : RGB
      {(c >> 16).to_u8!, (c >> 8).to_u8!, c.to_u8!}
    end

    private def self.hex_value(s : String) : Int32?
      s.each_char.all?(&.hex?) ? s.to_i(16) : nil
    end

    private def self.high(v16 : Int32) : UInt8
      (v16 >> 8).to_u8!
    end

    # sRGB channel *c* in linear light, 0.0-1.0.
    def self.linear(c : UInt8) : Float64
      v = c / 255.0
      v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4
    end

    # Linear light *v* as an sRGB channel.
    def self.encode(v : Float64) : UInt8
      e = v <= 0.0031308 ? v * 12.92 : 1.055 * v.clamp(0.0, 1.0) ** (1 / 2.4) - 0.055
      (e * 255 + 0.5).clamp(0.0, 255.0).to_u8
    end

    # Relative luminance (WCAG 2), 0.0-1.0.
    def self.luminance(rgb : RGB) : Float64
      0.2126 * linear(rgb[0]) + 0.7152 * linear(rgb[1]) + 0.0722 * linear(rgb[2])
    end

    # Contrast ratio (WCAG 2), 1.0-21.0.
    def self.contrast(a : RGB, b : RGB) : Float64
      la = luminance(a)
      lb = luminance(b)
      la, lb = lb, la if lb > la
      (la + 0.05) / (lb + 0.05)
    end

    # Perceived brightness (W3C AERT), 0.0-1.0.
    def self.perceived_luminance(rgb : RGB) : Float64
      (0.299 * rgb[0] + 0.587 * rgb[1] + 0.114 * rgb[2]) / 255.0
    end

    # *a* moved towards *b* by *t* (0.0: *a*, 1.0: *b*) in linear light.
    def self.mix(a : RGB, b : RGB, t : Float64) : RGB
      {mix1(a[0], b[0], t), mix1(a[1], b[1], t), mix1(a[2], b[2], t)}
    end

    private def self.mix1(a : UInt8, b : UInt8, t : Float64) : UInt8
      la = linear(a)
      encode(la + (linear(b) - la) * t)
    end

    # *a* moved towards *b* by *t* (0.0: *a*, 1.0: *b*) in OKLab, where equal
    # steps look equal and hues stay steady.
    def self.mix_oklab(a : RGB, b : RGB, t : Float64) : RGB
      l1, a1, b1 = oklab(a)
      l2, a2, b2 = oklab(b)
      from_oklab(l1 + (l2 - l1) * t, a1 + (a2 - a1) * t, b1 + (b2 - b1) * t)
    end

    # *rgb* as OKLab (L, a, b), after Björn Ottosson.
    def self.oklab(rgb : RGB) : {Float64, Float64, Float64}
      r, g, b = linear(rgb[0]), linear(rgb[1]), linear(rgb[2])
      l = Math.cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
      m = Math.cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
      s = Math.cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
      {0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
       1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
       0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s}
    end

    # OKLab (*l*, *a*, *b*) as sRGB, clamped to the gamut.
    def self.from_oklab(l : Float64, a : Float64, b : Float64) : RGB
      lc = (l + 0.3963377774 * a + 0.2158037573 * b) ** 3
      mc = (l - 0.1055613458 * a - 0.0638541728 * b) ** 3
      sc = (l - 0.0894841775 * a - 1.2914855480 * b) ** 3
      {encode(4.0767416621 * lc - 3.3077115913 * mc + 0.2309699292 * sc),
       encode(-1.2684380046 * lc + 2.6097574011 * mc - 0.3413193965 * sc),
       encode(-0.0041960863 * lc - 0.7034186147 * mc + 1.7076147010 * sc)}
    end

    # *fg* moved towards white or black just enough for contrast *ratio*
    # with *bg*.
    def self.ensure_contrast(fg : RGB, bg : RGB, ratio : Float64) : RGB
      return fg if ratio <= 1.0 || contrast(fg, bg) >= ratio
      white = {255_u8, 255_u8, 255_u8}
      black = {0_u8, 0_u8, 0_u8}
      wc = contrast(white, bg)
      bc = contrast(black, bg)
      targets = wc >= bc ? {white, black} : {black, white}
      targets.each do |target|
        next if contrast(target, bg) < ratio
        lo = 0.0
        hi = 1.0
        12.times do
          mid = (lo + hi) / 2
          if contrast(mix(fg, target, mid), bg) >= ratio
            hi = mid
          else
            lo = mid
          end
        end
        return mix(fg, target, hi)
      end
      targets[0]
    end

    # A color in CIELAB (D65 white).
    struct Lab
      getter l : Float64
      getter a : Float64
      getter b : Float64

      def initialize(@l : Float64, @a : Float64, @b : Float64)
      end

      XN = 0.95047
      ZN = 1.08883

      def self.from_rgb(rgb : RGB) : Lab
        r = Palette.linear(rgb[0])
        g = Palette.linear(rgb[1])
        b = Palette.linear(rgb[2])
        x = f((0.4124564 * r + 0.3575761 * g + 0.1804375 * b) / XN)
        y = f(0.2126729 * r + 0.7151522 * g + 0.0721750 * b)
        z = f((0.0193339 * r + 0.1191920 * g + 0.9503041 * b) / ZN)
        new(116 * y - 16, 500 * (x - y), 200 * (y - z))
      end

      def to_rgb : RGB
        y = (@l + 16) / 116
        x = @a / 500 + y
        z = y - @b / 200
        xf = finv(x) * XN
        yf = finv(y)
        zf = finv(z) * ZN
        {Palette.encode(3.2404542 * xf - 1.5371385 * yf - 0.4985314 * zf),
         Palette.encode(-0.9692660 * xf + 1.8760108 * yf + 0.0415560 * zf),
         Palette.encode(0.0556434 * xf - 0.2040259 * yf + 1.0572252 * zf)}
      end

      # *self* moved towards *other* by *t*.
      def lerp(other : Lab, t : Float64) : Lab
        Lab.new(@l + (other.l - @l) * t, @a + (other.a - @a) * t, @b + (other.b - @b) * t)
      end

      private def self.f(t : Float64) : Float64
        t > 0.008856 ? Math.cbrt(t) : 7.787 * t + 16.0 / 116
      end

      private def finv(t : Float64) : Float64
        t3 = t * t * t
        t3 > 0.008856 ? t3 : (t - 16.0 / 116) / 7.787
      end
    end

    # Yields colors 16-255 interpolated in CIELAB between *bg*, colors 1-6
    # of *base* and *fg*; light themes keep a dark-to-light cube unless
    # *harmonious*.
    def self.generate(base : Indexable(RGB), bg : RGB, fg : RGB, harmonious : Bool, & : Int32, RGB ->) : Nil
      corners = StaticArray(Lab, 8).new { |i| Lab.from_rgb(i == 0 ? bg : i == 7 ? fg : base[i]) }
      if corners[7].l < corners[0].l && !harmonious
        corners[0], corners[7] = corners[7], corners[0]
      end
      6.times do |ri|
        tr = ri / 5
        c0 = corners[0].lerp(corners[1], tr)
        c1 = corners[2].lerp(corners[3], tr)
        c2 = corners[4].lerp(corners[5], tr)
        c3 = corners[6].lerp(corners[7], tr)
        6.times do |gi|
          tg = gi / 5
          c4 = c0.lerp(c1, tg)
          c5 = c2.lerp(c3, tg)
          6.times do |bi|
            yield 16 + 36 * ri + 6 * gi + bi, c4.lerp(c5, bi / 5).to_rgb
          end
        end
      end
      24.times do |i|
        yield 232 + i, corners[0].lerp(corners[7], (i + 1) / 25).to_rgb
      end
    end
  end
end
