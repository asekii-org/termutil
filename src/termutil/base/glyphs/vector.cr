module TermUtil::Glyphs
  # :nodoc:
  # A registration the glyph protocol rejects, and the reply's reason.
  class Error < Exception
    getter reason : Reason

    def initialize(@reason : Reason)
      super(@reason.code)
    end
  end

  # :nodoc:
  # An affine matrix as SVG's `matrix(a b c d e f)`:
  # x' = a·x + c·y + e, y' = b·x + d·y + f.
  record Matrix, a : Float64 = 1.0, b : Float64 = 0.0, c : Float64 = 0.0, d : Float64 = 1.0,
    e : Float64 = 0.0, f : Float64 = 0.0 do
    def apply(x : Float64, y : Float64) : {Float64, Float64}
      {a * x + c * y + e, b * x + d * y + f}
    end

    # The matrix that applies this one, then *o*.
    def then(o : Matrix) : Matrix
      Matrix.new(o.a * a + o.c * b, o.b * a + o.d * b, o.a * c + o.c * d, o.b * c + o.d * d,
        o.a * e + o.c * f + o.e, o.b * e + o.d * f + o.f)
    end

    def invert : Matrix?
      det = a * d - b * c
      return nil if det == 0 || !det.finite?
      Matrix.new(d / det, -b / det, -c / det, a / det, (c * f - d * e) / det, (b * e - a * f) / det)
    end

    # The smaller and the larger factor the matrix scales lengths by.
    def singular_values : {Float64, Float64}
      p = (a + d) / 2
      q = (a - d) / 2
      r = (b + c) / 2
      s = (b - c) / 2
      u = Math.sqrt(p * p + s * s)
      v = Math.sqrt(q * q + r * r)
      {(u - v).abs, u + v}
    end
  end

  # :nodoc:
  # A colour of a vector glyph, not premultiplied, channels 0 to 1: the
  # foreground with alpha *a* when *fg*, else sRGB.
  record Color, fg : Bool, r : Float32, g : Float32, b : Float32, a : Float32

  # :nodoc:
  # A gradient stop.
  record Stop, offset : Float64, color : Color

  # :nodoc:
  # How a gradient continues past its ends (SVG's `spreadMethod`).
  enum Spread
    Pad
    Reflect
    Repeat
  end

  # :nodoc:
  # A linear (`x1 y1 x2 y2`) or radial (`fx fy fr cx cy r`) gradient in
  # its own coordinates, which *matrix* maps to the layer's.
  class Gradient
    getter? radial : Bool
    getter coords : StaticArray(Float64, 6)
    getter spread : Spread
    getter matrix : Matrix
    getter stops : Array(Stop)

    def initialize(@radial, @coords, @spread, @matrix, @stops)
    end
  end

  # :nodoc:
  alias Paint = Color | Gradient

  # :nodoc:
  # Path data in absolute coordinates: one entry of `#ops` per segment and
  # its end point last in `#points` (two values per point; none for a close).
  class Path
    enum Op : UInt8
      Move
      Line
      Quad
      Cubic
      Close
    end

    getter ops = [] of Op
    getter points = [] of Float64

    # Yields each op and the index of its first value in `#points`.
    def each(& : Op, Int32 ->) : Nil
      i = 0
      @ops.each do |op|
        yield op, i
        i += values(op)
      end
    end

    def self.values(op : Op) : Int32
      case op
      in .move?, .line? then 2
      in .quad?         then 4
      in .cubic?        then 6
      in .close?        then 0
      end
    end

    protected def values(op : Op) : Int32
      Path.values(op)
    end

    protected def add(op : Op, *values) : Nil
      @ops << op
      values.each { |v| @points << v }
    end
  end

  # :nodoc:
  # Fill rule (SVG's `fill-rule`).
  enum Rule
    NonZero
    EvenOdd
  end

  # :nodoc:
  enum Cap
    Butt
    Round
    Square
  end

  # :nodoc:
  enum Join
    Round
    Bevel
    Miter
  end

  # :nodoc:
  # A layer of a vector glyph: a fill, a stroke, or a clip over the next
  # `#clips` layers. Its path goes through `#matrix` into the viewBox.
  class Layer
    enum Kind
      Fill
      Stroke
      Clip
    end

    getter kind : Kind
    getter rule : Rule = Rule::NonZero
    getter paint : Paint? = nil
    getter width = 0.0
    getter cap = Cap::Round
    getter join = Join::Round
    getter miter_limit = 4.0
    getter clips = 0
    getter matrix = Matrix.new
    getter path = Path.new

    def initialize(@kind)
    end

    protected setter rule, paint, width, cap, join, miter_limit, clips, matrix
  end

  # :nodoc:
  # A glyph registered in the `vg` format: layers of SVG path data placed
  # by a viewBox. `.parse` validates it as the glyph protocol requires.
  # *serial* is unique per parsed glyph, for caches.
  class Vector
    MAX_PAYLOAD  = 32 * 1024
    MAX_LAYERS   =         128
    MAX_STOPS    =          16
    MAX_SEGMENTS =        2048
    MAX_LENGTH   =        64.0
    MAX_SCALE    =      4096.0
    MAX_VIEW_BOX = 1_000_000.0

    @@serials = Atomic(UInt64).new(0_u64)

    getter layers : Array(Layer)
    getter view_box : {Float64, Float64, Float64, Float64}
    getter fit : SizeMode
    getter halign : HAlign
    getter valign : VAlign
    getter width : Int32
    getter serial : UInt64
    # Whether every colour is the foreground: drawn as a coverage mask.
    getter? foreground : Bool
    # Whether any colour is the foreground.
    getter? uses_foreground : Bool

    protected def initialize(@layers, @view_box, @fit, @halign, @valign, @width)
      @serial = @@serials.add(1_u64) + 1
      colours = [] of Color
      @layers.each do |l|
        case p = l.paint
        when Color    then colours << p
        when Gradient then p.stops.each { |s| colours << s.color }
        end
      end
      @foreground = colours.all?(&.fg)
      @uses_foreground = colours.any?(&.fg)
    end

    # Parses *payload* placed by the request's *vb*, *fit* and *align*
    # values; raises `Error` with the reason of the first failure, in the
    # protocol's order: placement, size, then content.
    def self.parse(payload : Bytes, vb : String?, fit : String?, align : String?, width : Int32 = 1) : Vector
      box = view_box(vb)
      mode = fit_mode(fit)
      h, v = alignment(align)
      raise Error.new(Reason::PayloadTooLarge) if payload.size > MAX_PAYLOAD
      size = mode.contain? ? Math.max(box[2], box[3]) : Math.min(box[2], box[3])
      layers = Parser.new(payload, box, size).layers
      new(layers, box, mode, h, v, width)
    end

    # The matrix from viewBox coordinates to a span *w* by *h* pixels, y
    # down from its top left.
    def placement(w : Float64, h : Float64) : Matrix
      x, y, vw, vh = @view_box
      sx = w / vw
      sy = h / vh
      case @fit
      when .cover?   then sx = sy = Math.max(sx, sy)
      when .stretch? then nil
      else                sx = sy = Math.min(sx, sy)
      end
      ox = offset(@halign, w - vw * sx)
      oy = offset(@valign, h - vh * sy)
      Matrix.new(sx, 0.0, 0.0, sy, ox - x * sx, oy - y * sy)
    end

    private def offset(align : HAlign | VAlign, room : Float64) : Float64
      case align
      when .start? then 0.0
      when .end?   then room
      else              room / 2
      end
    end

    private def self.malformed : NoReturn
      raise Error.new(Reason::MalformedPayload)
    end

    private def self.view_box(vb : String?) : {Float64, Float64, Float64, Float64}
      malformed unless vb
      s = Scanner.new(vb.to_slice, Reason::MalformedPayload)
      x = s.number!
      s.separator
      y = s.number!
      s.separator
      w = s.number!
      s.separator
      h = s.number!
      malformed unless s.done?
      malformed unless w > 0 && h > 0 && w <= h * MAX_SCALE && h <= w * MAX_SCALE
      malformed unless {x, y, w, h}.all? { |n| n.abs <= MAX_VIEW_BOX }
      {x, y, w, h}
    end

    private def self.fit_mode(fit : String?) : SizeMode
      case fit
      when nil, "contain" then SizeMode::Contain
      when "cover"        then SizeMode::Cover
      when "stretch"      then SizeMode::Stretch
      else                     malformed
      end
    end

    private def self.alignment(align : String?) : {HAlign, VAlign}
      return {HAlign::Center, VAlign::Center} unless align
      h, comma, v = align.partition(',')
      malformed if comma.empty?
      ha = HAlign.from_wire(h) || malformed
      va = VAlign.from_wire(v) || malformed
      malformed if va.baseline?
      {ha, va}
    end
  end

  # Lexes the numbers of path data, headers and viewBoxes. A number too
  # large for a 32-bit float raises *too_large*.
  private class Scanner
    getter pos = 0

    def initialize(@data : Bytes, @too_large : Reason)
    end

    def done? : Bool
      @pos >= @data.size
    end

    def peek : UInt8
      @pos < @data.size ? @data[@pos] : 0_u8
    end

    def advance : Nil
      @pos += 1
    end

    # The bytes from *start* to the current position.
    def slice(start : Int32) : Bytes
      @data[start, @pos - start]
    end

    def accept?(c : Char) : Bool
      return false unless peek == c.ord
      @pos += 1
      true
    end

    def expect(c : Char) : Nil
      malformed unless accept?(c)
    end

    def expect(s : String) : Nil
      malformed unless word?(s)
    end

    def word?(s : String) : Bool
      return false unless @pos + s.bytesize <= @data.size && @data[@pos, s.bytesize] == s.to_slice
      @pos += s.bytesize
      true
    end

    def wsp : Nil
      while peek == ' '.ord
        @pos += 1
      end
    end

    # Skips spaces with at most one comma among them; returns whether there
    # was a comma (a number must follow one).
    def separator : Bool
      wsp
      return false unless accept?(',')
      wsp
      true
    end

    def number_start? : Bool
      c = peek
      c.unsafe_chr.ascii_number? || c == '+'.ord || c == '-'.ord || c == '.'.ord
    end

    def number! : Float64
      number? || malformed
    end

    def number? : Float64?
      start = @pos
      i = @pos
      i += 1 if i < @data.size && (@data[i] == '+'.ord || @data[i] == '-'.ord)
      digits = 0
      while i < @data.size && @data[i].unsafe_chr.ascii_number?
        i += 1
        digits += 1
      end
      if i < @data.size && @data[i] == '.'.ord
        i += 1
        frac = 0
        while i < @data.size && @data[i].unsafe_chr.ascii_number?
          i += 1
          frac += 1
        end
        malformed if frac == 0
        digits += frac
      end
      if digits == 0
        malformed if i > start
        return nil
      end
      if i < @data.size && (@data[i] == 'e'.ord || @data[i] == 'E'.ord)
        i += 1
        i += 1 if i < @data.size && (@data[i] == '+'.ord || @data[i] == '-'.ord)
        exp = 0
        while i < @data.size && @data[i].unsafe_chr.ascii_number?
          i += 1
          exp += 1
        end
        malformed if exp == 0
      end
      @pos = i
      v = String.new(@data[start, i - start]).to_f32?(whitespace: false, strict: true)
      raise Error.new(@too_large) unless v
      v.to_f64
    end

    # A run of ASCII letters.
    def name : String
      start = @pos
      while peek.unsafe_chr.ascii_letter?
        @pos += 1
      end
      String.new(@data[start, @pos - start])
    end

    def flag : Bool
      c = peek
      malformed unless c == '0'.ord || c == '1'.ord
      @pos += 1
      c == '1'.ord
    end

    def malformed : NoReturn
      raise Error.new(Reason::MalformedPayload)
    end
  end

  # Parses the layers of a `vg` payload and checks the limits, measured in
  # viewBox size *size*.
  private class Parser
    @layers = [] of Layer
    @segments = 0
    @length = 0.0
    @over = false

    def initialize(@payload : Bytes, @box : {Float64, Float64, Float64, Float64}, @size : Float64)
    end

    def layers : Array(Layer)
      @payload.each { |b| malformed unless 0x20 <= b <= 0x7e }
      start = 0
      loop do
        stop = @payload.index('|'.ord.to_u8, start) || @payload.size
        layer(@payload[start, stop - start])
        break if stop == @payload.size
        start = stop + 1
      end
      clips
      limits
      @layers
    end

    private def malformed : NoReturn
      raise Error.new(Reason::MalformedPayload)
    end

    private def layer(data : Bytes) : Nil
      colon = data.index(':'.ord.to_u8) || malformed
      layer = header(Scanner.new(data[0, colon], Reason::OutlineTooLarge))
      path(Scanner.new(data[colon + 1..], Reason::OutlineTooLarge), layer.path)
      @layers << layer
    end

    private def header(s : Scanner) : Layer
      kind = case s.name
             when "fill"   then Layer::Kind::Fill
             when "stroke" then Layer::Kind::Stroke
             when "clip"   then Layer::Kind::Clip
             else               malformed
             end
      s.expect('=')
      layer = Layer.new(kind)
      case kind
      in .fill?
        layer.rule = rule(s)
        s.expect(',')
        layer.paint = paint(s, true)
      in .stroke?
        layer.width = s.number!
        malformed unless layer.width > 0
        styles(s, layer)
        s.expect(',')
        layer.paint = paint(s, true)
      in .clip?
        n = 0
        digits = 0
        while s.peek.unsafe_chr.ascii_number?
          n = n * 10 + (s.peek - '0'.ord) if n < 1000
          digits += 1
          s.advance
        end
        malformed unless digits > 0 && 1 <= n <= 127
        layer.clips = n
        s.expect(',')
        layer.rule = rule(s)
      end
      if s.accept?(',')
        s.expect('m')
        layer.matrix = matrix(s)
      end
      malformed unless s.done?
      if kind.stroke?
        malformed if layer.width * layer.matrix.singular_values[1] > @size
      end
      layer
    end

    private def rule(s : Scanner) : Rule
      case s.name
      when "nonzero" then Rule::NonZero
      when "evenodd" then Rule::EvenOdd
      else                malformed
      end
    end

    private def styles(s : Scanner, layer : Layer) : Nil
      caps = joins = count = 0
      while s.accept?('/')
        malformed if (count += 1) > 2
        case style = s.name
        when "round"
          nil
        when "butt", "square"
          caps += 1
          layer.cap = style == "butt" ? Cap::Butt : Cap::Square
        when "bevel"
          joins += 1
          layer.join = Join::Bevel
        when "miter"
          joins += 1
          layer.join = Join::Miter
          if limit = s.number?
            malformed unless 1 <= limit <= 1000
            layer.miter_limit = limit
          end
        else
          malformed
        end
      end
      malformed if caps > 1 || joins > 1
    end

    # A colour, or a gradient when *gradients*.
    private def paint(s : Scanner, gradients : Bool) : Paint
      if s.accept?('#')
        start = s.pos
        while s.peek.unsafe_chr.hex?
          s.advance
        end
        hex = String.new(s.slice(start))
        malformed unless hex.size.in?(6, 8)
        v = hex.to_u32(16)
        v = (v << 8) | 0xff if hex.size == 6
        return Color.new(false, (v >> 24) / 255_f32, ((v >> 16) & 0xff) / 255_f32, ((v >> 8) & 0xff) / 255_f32,
          (v & 0xff) / 255_f32)
      end
      case word = s.name
      when "fg"
        alpha = 1.0
        if s.accept?('@')
          alpha = s.number!
          malformed unless 0 <= alpha <= 1
        end
        Color.new(true, 1_f32, 1_f32, 1_f32, alpha.to_f32)
      when "lin", "rad"
        malformed unless gradients
        gradient(s, word == "rad")
      else
        malformed
      end
    end

    private def gradient(s : Scanner, radial : Bool) : Gradient
      s.expect('(')
      s.wsp
      coords = StaticArray(Float64, 6).new(0.0)
      (radial ? 6 : 4).times do |i|
        s.separator if i > 0
        coords[i] = s.number!
      end
      malformed if radial && (coords[2] < 0 || coords[5] < 0)
      s.wsp
      spread = Spread::Pad
      m = Matrix.new
      word = s.name
      case word
      when "pad"     then spread = Spread::Pad
      when "reflect" then spread = Spread::Reflect
      when "repeat"  then spread = Spread::Repeat
      when "m"       then m = matrix(s)
      when ""        then nil
      else                malformed
      end
      unless word == "m" || word.empty?
        s.wsp
        if s.accept?('m')
          m = matrix(s)
        end
      end
      s.wsp
      stops = [] of Stop
      while s.accept?('/')
        s.wsp
        offset = s.number!
        malformed unless 0 <= offset <= 1
        malformed if (last = stops.last?) && offset < last.offset
        malformed unless s.peek == ' '.ord
        s.wsp
        colour = paint(s, false).as(Color)
        stops << Stop.new(offset, colour)
        s.wsp
      end
      s.expect(')')
      malformed if stops.size < 2
      @over = true if stops.size > Vector::MAX_STOPS
      Gradient.new(radial, coords, spread, m, stops)
    end

    private def matrix(s : Scanner) : Matrix
      s.wsp
      v = StaticArray(Float64, 6).new(0.0)
      6.times do |i|
        s.separator if i > 0
        v[i] = s.number!
      end
      m = Matrix.new(v[0], v[1], v[2], v[3], v[4], v[5])
      lo, hi = m.singular_values
      malformed unless lo >= 1 / Vector::MAX_SCALE && hi <= Vector::MAX_SCALE
      m
    end

    # Path data: absolute ops with arcs as cubics, S and T resolved.
    private def path(s : Scanner, dst : Path) : Nil
      s.wsp
      malformed unless s.peek == 'M'.ord || s.peek == 'm'.ord
      cx = cy = sx = sy = 0.0
      # Last control point of a cubic or quadratic, for S and T.
      kx = ky = 0.0
      last = 'M'
      closed = false
      until s.done?
        cmd = s.peek.unsafe_chr
        malformed unless "MmLlHhVvCcSsQqTtAaZz".includes?(cmd)
        s.advance
        s.wsp
        up = cmd.upcase
        if up == 'Z'
          unless closed
            dst.add(Path::Op::Close)
            closed = true
          end
          cx, cy = sx, sy
          last = 'Z'
          s.wsp
          next
        end
        rel = cmd.ascii_lowercase?
        if closed && up != 'M'
          dst.add(Path::Op::Move, cx, cy)
          sx, sy = cx, cy
        end
        closed = false
        first = true
        loop do
          ox = rel ? cx : 0.0
          oy = rel ? cy : 0.0
          case up
          when 'M'
            x = s.number! + ox
            s.separator
            y = s.number! + oy
            if first
              dst.add(Path::Op::Move, x, y)
              sx, sy = x, y
            else
              dst.add(Path::Op::Line, x, y)
            end
            cx, cy = x, y
          when 'L'
            x = s.number! + ox
            s.separator
            y = s.number! + oy
            dst.add(Path::Op::Line, x, y)
            cx, cy = x, y
          when 'H'
            cx = s.number! + ox
            dst.add(Path::Op::Line, cx, cy)
          when 'V'
            cy = s.number! + oy
            dst.add(Path::Op::Line, cx, cy)
          when 'C', 'S'
            if up == 'C'
              x1 = s.number! + ox
              s.separator
              y1 = s.number! + oy
              s.separator
            elsif last == 'C' || last == 'S'
              x1, y1 = 2 * cx - kx, 2 * cy - ky
            else
              x1, y1 = cx, cy
            end
            x2 = s.number! + ox
            s.separator
            y2 = s.number! + oy
            s.separator
            x = s.number! + ox
            s.separator
            y = s.number! + oy
            dst.add(Path::Op::Cubic, x1, y1, x2, y2, x, y)
            kx, ky = x2, y2
            cx, cy = x, y
          when 'Q', 'T'
            if up == 'Q'
              x1 = s.number! + ox
              s.separator
              y1 = s.number! + oy
              s.separator
            elsif last == 'Q' || last == 'T'
              x1, y1 = 2 * cx - kx, 2 * cy - ky
            else
              x1, y1 = cx, cy
            end
            x = s.number! + ox
            s.separator
            y = s.number! + oy
            dst.add(Path::Op::Quad, x1, y1, x, y)
            kx, ky = x1, y1
            cx, cy = x, y
          when 'A'
            rx = s.number!
            s.separator
            ry = s.number!
            s.separator
            angle = s.number!
            s.separator
            large = s.flag
            s.separator
            sweep = s.flag
            s.separator
            x = s.number! + ox
            s.separator
            y = s.number! + oy
            arc(dst, cx, cy, rx, ry, angle, large, sweep, x, y)
            cx, cy = x, y
          end
          last = up
          first = false
          if s.separator
            malformed unless s.number_start?
          end
          break unless s.number_start?
        end
      end
    end

    # SVG 2 arc implementation notes: endpoint to center parameters, then
    # one cubic per quarter turn or part of one.
    private def arc(dst : Path, x1 : Float64, y1 : Float64, rx : Float64, ry : Float64, angle : Float64,
                    large : Bool, sweep : Bool, x2 : Float64, y2 : Float64) : Nil
      return if x1 == x2 && y1 == y2
      rx = rx.abs
      ry = ry.abs
      if rx == 0 || ry == 0
        dst.add(Path::Op::Line, x2, y2)
        return
      end
      phi = angle * Math::PI / 180
      cos = Math.cos(phi)
      sin = Math.sin(phi)
      dx = (x1 - x2) / 2
      dy = (y1 - y2) / 2
      x1p = cos * dx + sin * dy
      y1p = -sin * dx + cos * dy
      lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
      if lambda > 1
        k = Math.sqrt(lambda)
        rx *= k
        ry *= k
      end
      num = rx * rx * ry * ry - rx * rx * y1p * y1p - ry * ry * x1p * x1p
      den = rx * rx * y1p * y1p + ry * ry * x1p * x1p
      coef = den == 0 ? 0.0 : Math.sqrt(Math.max(0.0, num / den))
      coef = -coef if large == sweep
      cxp = coef * rx * y1p / ry
      cyp = -coef * ry * x1p / rx
      ccx = cos * cxp - sin * cyp + (x1 + x2) / 2
      ccy = sin * cxp + cos * cyp + (y1 + y2) / 2
      ux = (x1p - cxp) / rx
      uy = (y1p - cyp) / ry
      vx = (-x1p - cxp) / rx
      vy = (-y1p - cyp) / ry
      theta = Math.atan2(uy, ux)
      delta = Math.atan2(ux * vy - uy * vx, ux * vx + uy * vy)
      delta -= 2 * Math::PI if !sweep && delta > 0
      delta += 2 * Math::PI if sweep && delta < 0
      n = (delta.abs / (Math::PI / 2) - 1e-9).ceil.to_i.clamp(1, 4)
      step = delta / n
      t = 4.0 / 3 * Math.tan(step / 4)
      n.times do |i|
        a0 = theta + step * i
        a1 = a0 + step
        p0x, p0y = arc_point(ccx, ccy, rx, ry, cos, sin, a0)
        p1x, p1y = arc_point(ccx, ccy, rx, ry, cos, sin, a1)
        d0x, d0y = arc_tangent(rx, ry, cos, sin, a0)
        d1x, d1y = arc_tangent(rx, ry, cos, sin, a1)
        p1x, p1y = x2, y2 if i == n - 1
        dst.add(Path::Op::Cubic, p0x + t * d0x, p0y + t * d0y, p1x - t * d1x, p1y - t * d1y, p1x, p1y)
      end
    end

    private def arc_point(cx : Float64, cy : Float64, rx : Float64, ry : Float64, cos : Float64, sin : Float64,
                          a : Float64) : {Float64, Float64}
      ca = Math.cos(a)
      sa = Math.sin(a)
      {cx + rx * cos * ca - ry * sin * sa, cy + rx * sin * ca + ry * cos * sa}
    end

    private def arc_tangent(rx : Float64, ry : Float64, cos : Float64, sin : Float64, a : Float64) : {Float64, Float64}
      ca = Math.cos(a)
      sa = Math.sin(a)
      {-rx * cos * sa - ry * sin * ca, -rx * sin * sa + ry * cos * ca}
    end

    # The layers a clip covers must exist and not be clips.
    private def clips : Nil
      @layers.each_with_index do |l, i|
        next unless l.kind.clip?
        malformed if i + l.clips >= @layers.size
        (1..l.clips).each { |k| malformed if @layers[i + k].kind.clip? }
      end
    end

    private def limits : Nil
      x, y, w, h = @box
      lo_x = x - @size
      hi_x = x + w + @size
      lo_y = y - @size
      hi_y = y + h + @size
      @over = true if @layers.size > Vector::MAX_LAYERS
      @layers.each do |l|
        m = l.matrix
        pen = l.kind.stroke? ? l.width * m.singular_values[1] : 0.0
        pts = l.path.points
        px = py = sx = sy = 0.0
        l.path.each do |op, i|
          @segments += 1
          @length += pen
          if op.close?
            @length += Math.hypot(sx - px, sy - py)
            px, py = sx, sy
            next
          end
          (Path.values(op) // 2).times do |k|
            qx, qy = m.apply(pts[i + 2 * k], pts[i + 2 * k + 1])
            @over = true unless lo_x <= qx <= hi_x && lo_y <= qy <= hi_y
            @length += Math.hypot(qx - px, qy - py) unless op.move?
            px, py = qx, qy
          end
          sx, sy = px, py if op.move?
        end
      end
      @over = true if @segments > Vector::MAX_SEGMENTS || @length > Vector::MAX_LENGTH * @size
      raise Error.new(Reason::OutlineTooLarge) if @over
    end
  end
end
