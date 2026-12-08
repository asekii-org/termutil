require "base64"
require "compress/zlib"
require "./images"

# :nodoc:
lib LibShm
  fun shm_open(name : UInt8*, oflag : Int32, mode : UInt32) : Int32
  fun shm_unlink(name : UInt8*) : Int32
end

class TermUtil::Terminal
  # :nodoc:
  # The keys of a kitty graphics command (`ESC _ G keys ; payload ESC \`).
  struct GraphicsCommand
    private FIRST = 'A'.ord
    private LAST  = 'z'.ord

    private enum Kind : UInt8
      None
      Letter
      Unsigned
      Signed
    end

    private KINDS = begin
      t = StaticArray(Kind, 58).new(Kind::None)
      "atode".each_char { |k| t[k.ord - FIRST] = Kind::Letter }
      "qfsvSOiIpmNxywhXYcrCUPQK".each_char { |k| t[k.ord - FIRST] = Kind::Unsigned }
      "zHV".each_char { |k| t[k.ord - FIRST] = Kind::Signed }
      t
    end

    private DEFAULTS = {'a' => 't'.ord, 't' => 'd'.ord, 'f' => 32, 'd' => 'a'.ord}

    @values = StaticArray(Int64, 58).new(0_i64)
    @given = 0_u64

    def initialize
      DEFAULTS.each { |k, v| @values[k.ord - FIRST] = v.to_i64 }
    end

    # Reads `key=value,…`; returns false when malformed.
    def parse(data : Bytes) : Bool
      i = 0
      n = data.size
      while i < n
        if data[i] == ','.ord
          i += 1
          next
        end
        k = data[i].to_i32
        return false unless FIRST <= k <= LAST && (kind = KINDS[k - FIRST]) != Kind::None
        return false unless i + 1 < n && data[i + 1] == '='.ord
        j = data.index(','.ord.to_u8, i + 2) || n
        return false unless v = value(kind, data[i + 2, j - i - 2])
        @values[k - FIRST] = v
        @given |= 1_u64 << (k - FIRST)
        i = j
      end
      true
    end

    def has?(key : Char) : Bool
      @given.bit(key.ord - FIRST) == 1
    end

    def char(key : Char) : Char
      @values[key.ord - FIRST].to_i32.unsafe_chr
    end

    def uint(key : Char) : UInt32
      @values[key.ord - FIRST].to_u32!
    end

    def int(key : Char) : Int32
      @values[key.ord - FIRST].to_i32!
    end

    private def value(kind : Kind, s : Bytes) : Int64?
      return nil if s.empty?
      return s.size == 1 ? s[0].to_i64 : nil if kind.letter?
      neg = kind.signed? && s[0] == '-'.ord
      s += 1 if neg
      return nil if s.empty?
      v = 0_i64
      s.each do |b|
        return nil unless '0'.ord <= b <= '9'.ord
        v = v * 10 + (b - '0'.ord)
        return nil if v > UInt32::MAX
      end
      neg ? -v : v
    end
  end

  # :nodoc:
  # A kitty graphics command that failed: its error code and message.
  class GraphicsError < Exception
    getter code : String

    def initialize(@code : String, message : String)
      super(message)
    end
  end

  # The first chunk of a transmission while more come, and the payload so far.
  @kitty_pending : GraphicsCommand? = nil
  @kitty_data = IO::Memory.new

  # :nodoc:
  def apc_dispatch(data : Bytes) : Nil
    return glyph_dispatch(data) if data.size >= 5 && data[0, 5] == "25a1;".to_slice
    return unless data.size > 0 && data[0] == 'G'.ord
    semi = data.index(';'.ord.to_u8)
    keys = semi ? data[1, semi - 1] : data[1..]
    payload = semi ? data[(semi + 1)..] : Bytes.empty
    cmd = GraphicsCommand.new
    return graphics_reply(cmd, "EINVAL:malformed command") unless cmd.parse(keys)
    if pending = @kitty_pending
      @kitty_data.write(payload)
      return if cmd.uint('m') == 1
      cmd = pending
      payload = @kitty_data.to_slice.dup
      @kitty_pending = nil
      @kitty_data.clear
    elsif cmd.uint('m') == 1 && cmd.char('a').in?('t', 'T', 'q', 'f')
      @kitty_pending = cmd
      @kitty_data.clear
      @kitty_data.write(payload)
      return
    end
    graphics_command(cmd, payload)
  rescue e : GraphicsError
    graphics_reply(cmd || GraphicsCommand.new, "#{e.code}:#{e.message}")
  end

  private def graphics_command(cmd : GraphicsCommand, payload : Bytes) : Nil
    case cmd.char('a')
    when 'q'
      cmd.has?('e') ? feature_reply(cmd) : transmit(cmd, payload)
    when 't', 'T' then transmit(cmd, payload)
    when 'p'      then put_image(cmd)
    when 'd'      then delete_images(cmd)
    when 'f'      then load_frame(cmd, payload)
    when 'a'      then control_animation(cmd)
    when 'c'      then compose_frames(cmd)
    else               raise GraphicsError.new("EINVAL", "unknown action #{cmd.char('a')}")
    end
  end

  private def transmit(cmd : GraphicsCommand, payload : Bytes) : Nil
    data = load_image_data(cmd, payload)
    data = inflate(data) if cmd.has?('o')
    w, h, pixels = decode_pixels(cmd, data)
    if cmd.char('a') == 'q'
      graphics_reply(cmd, "OK")
      return
    end
    id = if cmd.uint('K') & K_ANONYMOUS != 0
           0_u32
         elsif cmd.has?('i')
           cmd.uint('i')
         else
           @graphics.new_id
         end
    image = Image.new(id, cmd.uint('I'), w, h, pixels)
    @graphics.add(image)
    if cmd.char('a') == 'T'
      put(cmd, image)
    else
      graphics_reply(cmd, "OK", image)
    end
  end

  # The bytes of the image from the medium `t` names.
  private def load_image_data(cmd : GraphicsCommand, payload : Bytes) : Bytes
    raw = begin
      Base64.decode(String.new(payload))
    rescue Base64::Error
      raise GraphicsError.new("EINVAL", "bad base64 data")
    end
    case cmd.char('t')
    when 'd' then raw
    when 'f', 't'
      path = String.new(raw)
      data = read_file(path, cmd)
      if cmd.char('t') == 't' && path.includes?("tty-graphics-protocol")
        File.delete?(path) rescue nil
      end
      data
    when 's' then read_shm(String.new(raw), cmd)
    else          raise GraphicsError.new("EINVAL", "unknown medium")
    end
  end

  private def read_file(path : String, cmd : GraphicsCommand) : Bytes
    File.open(path) do |f|
      f.seek(cmd.uint('O').to_i64) if cmd.has?('O')
      size = cmd.has?('S') ? cmd.uint('S').to_i : (f.size - f.pos).to_i
      raise GraphicsError.new("EINVAL", "image file too large") if size > Graphics::LIMIT
      buf = Bytes.new(size)
      f.read_fully(buf)
      buf
    end
  rescue e : File::Error | IO::EOFError
    raise GraphicsError.new("EBADF", e.message || "cannot read #{path}")
  end

  private def read_shm(name : String, cmd : GraphicsCommand) : Bytes
    fd = LibShm.shm_open(name, LibC::O_RDONLY, 0_u32)
    raise GraphicsError.new("EBADF", "cannot open shared memory #{name}") if fd < 0
    io = IO::FileDescriptor.new(fd)
    begin
      io.seek(cmd.uint('O').to_i64) if cmd.has?('O')
      size = cmd.has?('S') ? cmd.uint('S').to_i : (io.info.size - io.pos).to_i
      raise GraphicsError.new("EINVAL", "image too large") if size > Graphics::LIMIT
      buf = Bytes.new(size)
      io.read_fully(buf)
      buf
    rescue e : IO::Error
      raise GraphicsError.new("EBADF", e.message || "cannot read shared memory")
    ensure
      io.close
      LibShm.shm_unlink(name)
    end
  end

  private def inflate(data : Bytes) : Bytes
    Compress::Zlib::Reader.open(IO::Memory.new(data)) do |z|
      buf = IO::Memory.new
      IO.copy(z, buf, Graphics::LIMIT)
      buf.to_slice
    end
  rescue Compress::Zlib::Error | Compress::Deflate::Error
    raise GraphicsError.new("EINVAL", "bad zlib data")
  end

  # Width, height and RGBA pixels of *data* in format `f`.
  private def decode_pixels(cmd : GraphicsCommand, data : Bytes) : {Int32, Int32, Bytes}
    case f = cmd.uint('f')
    when 100
      png = PNG.decode(data) || raise GraphicsError.new("EBADPNG", "not a PNG image")
      {png.width, png.height, png.rgba}
    when 24, 32
      w = cmd.uint('s').to_i
      h = cmd.uint('v').to_i
      raise GraphicsError.new("EINVAL", "no size given") unless w > 0 && h > 0
      raise GraphicsError.new("EINVAL", "image too large") if w.to_i64 * h * 4 > Graphics::LIMIT
      bpp = f == 24 ? 3 : 4
      raise GraphicsError.new("ENODATA", "too little data") if data.size < w * h * bpp
      return {w, h, data[0, w * h * 4].dup} if bpp == 4
      rgba = Bytes.new(w * h * 4)
      (w * h).times do |i|
        rgba[i * 4] = data[i * 3]
        rgba[i * 4 + 1] = data[i * 3 + 1]
        rgba[i * 4 + 2] = data[i * 3 + 2]
        rgba[i * 4 + 3] = 255_u8
      end
      {w, h, rgba}
    else
      raise GraphicsError.new("EINVAL", "unknown format #{f}")
    end
  end

  private def put_image(cmd : GraphicsCommand) : Nil
    image = if cmd.has?('i')
              @graphics.images[cmd.uint('i')]?
            elsif cmd.has?('I')
              @graphics.by_number(cmd.uint('I'))
            end
    raise GraphicsError.new("ENOENT", "no such image") unless image
    put(cmd, image)
  end

  private def put(cmd : GraphicsCommand, image : Image) : Nil
    x = cmd.uint('x').to_i.clamp(0, image.width)
    y = cmd.uint('y').to_i.clamp(0, image.height)
    w = cmd.uint('w').to_i
    h = cmd.uint('h').to_i
    w = image.width - x if w <= 0 || x + w > image.width
    h = image.height - y if h <= 0 || y + h > image.height
    if cmd.uint('U') == 1
      place_virtual(image, cmd.uint('p'), cmd.uint('c').to_i, cmd.uint('r').to_i, {x, y, w, h})
      return graphics_reply(cmd, "OK", image)
    end
    place_image(image, cmd.uint('p'), cmd.uint('c').to_i, cmd.uint('r').to_i, {x, y, w, h},
      {cmd.uint('X').to_i, cmd.uint('Y').to_i}, cmd.int('z'), still: cmd.uint('C') == 1,
      contain: cmd.uint('K') & K_CONTAIN != 0)
    graphics_reply(cmd, "OK", image)
  end

  private def delete_images(cmd : GraphicsCommand) : Nil
    what = cmd.char('d')
    free = what.uppercase?
    list = @screen.list
    top = list.active_top
    covers = ->(p : Placement, col : Int32?, row : Int32?) do
      r = p.index - top
      (col.nil? || p.col <= col < p.col + p.cols) && (row.nil? || r <= row < r + p.rows)
    end
    case what.downcase
    when 'a'
      @graphics.delete(free) { |p| p.list.same?(list) && p.index >= top }
    when 'i'
      id = cmd.uint('i')
      pid = cmd.has?('p') ? cmd.uint('p') : nil
      @graphics.delete(free) { |p| p.image.id == id && (pid.nil? || p.id == pid) }
      @graphics.delete_virtual(free) { |v| v.image.id == id && (pid.nil? || v.id == pid) }
    when 'n'
      if img = @graphics.by_number(cmd.uint('I'))
        pid = cmd.has?('p') ? cmd.uint('p') : nil
        @graphics.delete(free) { |p| p.image.same?(img) && (pid.nil? || p.id == pid) }
        @graphics.delete_virtual(free) { |v| v.image.same?(img) && (pid.nil? || v.id == pid) }
      end
    when 'c'
      c = @screen.cursor
      @graphics.delete(free) { |p| p.list.same?(list) && covers.call(p, c.x, c.y) }
    when 'p'
      x = cmd.int('x') - 1
      y = cmd.int('y') - 1
      @graphics.delete(free) { |p| p.list.same?(list) && covers.call(p, x, y) }
    when 'q'
      x = cmd.int('x') - 1
      y = cmd.int('y') - 1
      z = cmd.int('z')
      @graphics.delete(free) { |p| p.list.same?(list) && p.z == z && covers.call(p, x, y) }
    when 'x'
      x = cmd.int('x') - 1
      @graphics.delete(free) { |p| p.list.same?(list) && covers.call(p, x, nil) }
    when 'y'
      y = cmd.int('y') - 1
      @graphics.delete(free) { |p| p.list.same?(list) && covers.call(p, nil, y) }
    when 'z'
      z = cmd.int('z')
      @graphics.delete(free) { |p| p.list.same?(list) && p.z == z }
    when 'r'
      lo = cmd.uint('x')
      hi = cmd.uint('y')
      @graphics.delete(free) { |p| lo <= p.image.id <= hi }
      @graphics.delete_virtual(free) { |v| lo <= v.image.id <= hi }
    when 'f'
      delete_frame(cmd, free)
    end
    damage
  end

  # Answers a command that named an image (`i` or `I`), unless `q` keeps
  # it quiet.
  private def graphics_reply(cmd : GraphicsCommand, message : String, image : Image? = nil,
                             frame : Int32? = nil) : Nil
    return unless cmd.has?('i') || cmd.has?('I')
    quiet = cmd.uint('q')
    return if quiet >= 2 || (quiet == 1 && message == "OK")
    @output << "\e_G"
    id = image.try(&.id) || cmd.uint('i')
    @output << "i=" << id if cmd.has?('i') || image
    @output << (cmd.has?('i') || image ? "," : "") << "I=" << cmd.uint('I') if cmd.has?('I')
    @output << ",p=" << cmd.uint('p') if cmd.has?('p')
    @output << ",r=" << frame if frame
    @output << ';' << message << "\e\\"
  end
end
