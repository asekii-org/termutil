require "./palette"

# A cell color: a true color, an index into the terminal's palette or
# the terminal's default foreground or background. Wraps the `UInt32` a
# `Cell` holds in `fg` and `bg`, so it converts with `#value` for free.
#
# ```
# TermUtil::Color.hex("#f25d94")
# TermUtil::Color.parse("orange")
# TermUtil::Color.rgb(255, 128, 0)
# TermUtil::Color.index(5)
# TermUtil::Cell.new('a'.ord.to_u32, fg: TermUtil::Color.hex("#ff8000").value)
# ```
struct TermUtil::Color
  # The terminal's default foreground.
  FOREGROUND = new(Palette::FOREGROUND)
  # The terminal's default background.
  BACKGROUND = new(Palette::BACKGROUND)

  # Returns the cell color: a `TrueColor`, a palette index or a default.
  getter value : UInt32

  # Wraps the cell color *value*.
  def initialize(@value : UInt32)
  end

  # Returns the true color *r*, *g*, *b*.
  def self.rgb(r : Int, g : Int, b : Int) : Color
    new(TrueColor.pack(r, g, b))
  end

  # :ditto:
  def self.rgb(rgb : Palette::RGB) : Color
    rgb(*rgb)
  end

  # Returns palette color *index*.
  #
  # Raises `ArgumentError` unless *index* lies in 0-255.
  def self.index(index : Int) : Color
    raise ArgumentError.new("palette index #{index} not in 0-255") unless 0 <= index <= 255
    new(index.to_u32)
  end

  # Returns the true color *spec* names: `#rgb`, `#rrggbb` (up to four
  # hex digits per channel), `rgb:r/g/b` or an X11 color name; nil when
  # it names none.
  def self.parse?(spec : String) : Color?
    Palette.parse(spec, lenient: true).try { |found| rgb(found) }
  end

  # Returns the true color *spec* names, as `.parse?`.
  #
  # Raises `ArgumentError` when *spec* names no color.
  def self.parse(spec : String) : Color
    parse?(spec) || raise ArgumentError.new("not a color: #{spec.inspect}")
  end

  # Returns the true color of the hex triplet *hex*, as `.parse`.
  def self.hex(hex : String) : Color
    parse(hex.starts_with?('#') ? hex : "##{hex}")
  end

  def true? : Bool
    TrueColor.true?(@value)
  end

  def default? : Bool
    @value == Palette::FOREGROUND || @value == Palette::BACKGROUND
  end

  # Returns the palette index, nil for a true or default color.
  def index : Int32?
    @value.to_i if @value < 256
  end

  # Returns the red, green and blue the color shows: palette colors as in
  # *palette* (index to color, as `Capabilities#palette`), else xterm's
  # defaults; nil for a default color.
  def rgb(palette : Hash(UInt32, Palette::RGB)? = nil) : Palette::RGB?
    return Palette.unpack(@value & 0xffffff) if true?
    return if @value >= 256
    palette.try(&.[@value]?) || (@value < 16 ? XTERM[@value] : Palette.cube(@value.to_i))
  end

  # Writes `#rrggbb`, the palette index or `foreground`/`background`.
  def to_s(io : IO) : Nil
    if true?
      io << Palette.to_hex(Palette.unpack(@value & 0xffffff))
    elsif @value < 256
      io << @value
    else
      io << (@value == Palette::FOREGROUND ? "foreground" : "background")
    end
  end

  private XTERM = Palette::COLORS.map { |spec| Palette.parse(spec).not_nil! }
end
