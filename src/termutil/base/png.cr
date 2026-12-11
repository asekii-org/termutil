require "compress/zlib"
require "digest/crc32"

# Reads and writes PNG images as straight (not premultiplied) RGBA8.
module TermUtil::PNG
  # :nodoc:
  SIGNATURE = Bytes[137, 80, 78, 71, 13, 10, 26, 10]

  # An image of *width* x *height* pixels, *rgba* holding its rows top
  # first, four bytes a pixel.
  record Image, width : Int32, height : Int32, rgba : Bytes

  private CHANNELS = {0 => 1, 2 => 3, 3 => 1, 4 => 2, 6 => 4}

  # :nodoc:
  PLAIN = [{0, 0, 1, 1}]
  # :nodoc:
  ADAM7 = [{0, 0, 8, 8}, {4, 0, 8, 8}, {0, 4, 4, 8}, {2, 0, 4, 4}, {0, 2, 2, 4}, {1, 0, 2, 2}, {0, 1, 1, 2}]

  # Decodes the PNG file *data* (any color type, bit depth and interlace),
  # or returns nil when it is malformed or has more than *max_pixels*
  # pixels.
  def self.decode(data : Bytes, max_pixels : Int = 4096 * 4096) : Image?
    return nil unless data.size > 8 && data[0, 8] == SIGNATURE
    pos = 8
    width = height = depth = ctype = interlace = 0
    palette = Bytes.empty
    trns = Bytes.empty
    idat = IO::Memory.new
    while pos + 8 <= data.size
      len = be32(data, pos)
      type = String.new(data[pos + 4, 4])
      body_at = pos + 8
      return nil if len < 0 || body_at + len + 4 > data.size
      body = data[body_at, len]
      case type
      when "IHDR"
        return nil unless len == 13
        width = be32(body, 0)
        height = be32(body, 4)
        depth = body[8].to_i32
        ctype = body[9].to_i32
        interlace = body[12].to_i32
        return nil unless body[10] == 0 && body[11] == 0 && interlace <= 1 # deflate, adaptive
      when "PLTE" then palette = body
      when "tRNS" then trns = body
      when "IDAT" then idat.write(body)
      when "IEND" then break
      end
      pos = body_at + len + 4
    end
    return nil unless channels = CHANNELS[ctype]?
    return nil unless {1, 2, 4, 8, 16}.includes?(depth) && width > 0 && height > 0
    return nil if width.to_i64 * height > max_pixels
    return nil if ctype == 3 && palette.empty?

    bits = channels * depth
    bpp = Math.max(1, bits // 8)
    passes = interlace == 1 ? ADAM7 : PLAIN
    size = 0_i64
    passes.each do |pass|
      pw, ph = pass_size(pass, width, height)
      size += (stride(pw, bits) + 1).to_i64 * ph if pw > 0 && ph > 0
    end
    return nil if size > Int32::MAX
    raw = Bytes.new(size.to_i32)
    idat.rewind
    Compress::Zlib::Reader.open(idat) { |z| z.read_fully(raw) }

    rgba = Bytes.new(width * height * 4)
    at = 0
    passes.each do |pass|
      pw, ph = pass_size(pass, width, height)
      next if pw <= 0 || ph <= 0
      st = stride(pw, bits)
      seg = raw[at, (st + 1) * ph]
      at += seg.size
      unfilter(seg, st, bpp, ph) || return nil
      x0, y0, dx, dy = pass
      ph.times do |py|
        row = seg[py * (st + 1) + 1, st]
        o = ((y0 + py * dy) * width + x0) * 4
        if dx == 1 && depth == 8 && ctype == 6
          (rgba + o).copy_from(row)
        elsif dx == 1 && depth == 8 && ctype == 2 && trns.empty?
          src = row.to_unsafe
          dst = rgba.to_unsafe + o
          pw.times do
            dst[0] = src[0]
            dst[1] = src[1]
            dst[2] = src[2]
            dst[3] = 255_u8
            src += 3
            dst += 4
          end
        else
          pw.times do |px|
            pixel(rgba, o + px * dx * 4, row, px, ctype, depth, palette, trns) || return nil
          end
        end
      end
    end
    Image.new(width, height, rgba)
  rescue IO::Error | Compress::Deflate::Error | Compress::Zlib::Error
    nil
  end

  # Encodes *rgba*, straight RGBA rows of *width* x *height* pixels with
  # the top row first, as a PNG file.
  def self.encode(rgba : Bytes, width : Int32, height : Int32) : Bytes
    raise ArgumentError.new("#{rgba.size} bytes for #{width}x#{height}") unless rgba.size == width * height * 4
    raw = IO::Memory.new
    Compress::Zlib::Writer.open(raw) do |z|
      stride = width * 4
      height.times do |y|
        z.write_byte(0_u8)
        z.write(rgba[y * stride, stride])
      end
    end
    header = IO::Memory.new
    header.write_bytes(width.to_u32, IO::ByteFormat::BigEndian)
    header.write_bytes(height.to_u32, IO::ByteFormat::BigEndian)
    header.write(Bytes[8, 6, 0, 0, 0])
    io = IO::Memory.new
    io.write(SIGNATURE)
    chunk(io, "IHDR", header.to_slice)
    chunk(io, "IDAT", raw.to_slice)
    chunk(io, "IEND", Bytes.empty)
    io.to_slice
  end

  private def self.chunk(io : IO, type : String, data : Bytes) : Nil
    io.write_bytes(data.size.to_u32, IO::ByteFormat::BigEndian)
    io.write(type.to_slice)
    io.write(data)
    crc = Digest::CRC32.update(data, Digest::CRC32.update(type.to_slice, Digest::CRC32.initial))
    io.write_bytes(crc, IO::ByteFormat::BigEndian)
  end

  private def self.pass_size(pass : {Int32, Int32, Int32, Int32}, width : Int32, height : Int32) : {Int32, Int32}
    x0, y0, dx, dy = pass
    {(width - x0 + dx - 1) // dx, (height - y0 + dy - 1) // dy}
  end

  private def self.stride(w : Int32, bits : Int32) : Int32
    (w * bits + 7) // 8
  end

  private def self.pixel(rgba : Bytes, o : Int32, row : Bytes, x : Int32, ctype : Int32, depth : Int32,
                         palette : Bytes, trns : Bytes) : Bool
    case ctype
    when 0
      v = sample(row, x, depth)
      g = scale8(v, depth)
      rgba[o] = rgba[o + 1] = rgba[o + 2] = g
      rgba[o + 3] = trns.size >= 2 && v == be16(trns, 0) ? 0_u8 : 255_u8
    when 2
      r, g, b = sample(row, 3 * x, depth), sample(row, 3 * x + 1, depth), sample(row, 3 * x + 2, depth)
      rgba[o] = scale8(r, depth)
      rgba[o + 1] = scale8(g, depth)
      rgba[o + 2] = scale8(b, depth)
      key = trns.size >= 6 && r == be16(trns, 0) && g == be16(trns, 2) && b == be16(trns, 4)
      rgba[o + 3] = key ? 0_u8 : 255_u8
    when 3
      i = sample(row, x, depth)
      return false unless 3 * i + 2 < palette.size
      rgba[o] = palette[3 * i]
      rgba[o + 1] = palette[3 * i + 1]
      rgba[o + 2] = palette[3 * i + 2]
      rgba[o + 3] = i < trns.size ? trns[i] : 255_u8
    when 4
      g = scale8(sample(row, 2 * x, depth), depth)
      rgba[o] = rgba[o + 1] = rgba[o + 2] = g
      rgba[o + 3] = scale8(sample(row, 2 * x + 1, depth), depth)
    else
      4.times { |c| rgba[o + c] = scale8(sample(row, 4 * x + c, depth), depth) }
    end
    true
  end

  # Reverses the row filters of *raw* (*height* rows of a filter byte and
  # *stride* bytes) in place, a loop per filter type; false for an unknown
  # type. The row above the first reads as zeros.
  private def self.unfilter(raw : Bytes, stride : Int32, bpp : Int32, height : Int32) : Bool
    return true if stride <= 0 || height <= 0
    return false if raw.size.to_i64 < (stride + 1).to_i64 * height
    zeros = Bytes.new(stride)
    up = zeros.to_unsafe
    line = raw.to_unsafe
    height.times do
      cur = line + 1
      case line.value
      when 0 then nil
      when 1 then unfilter_sub(cur, stride, bpp)
      when 2 then unfilter_up(cur, up, stride)
      when 3 then unfilter_average(cur, up, stride, bpp)
      when 4 then unfilter_paeth(cur, up, stride, bpp)
      else        return false
      end
      up = cur
      line += stride + 1
    end
    true
  end

  private def self.unfilter_sub(cur : UInt8*, n : Int32, bpp : Int32) : Nil
    i = bpp
    while i < n
      cur[i] = cur[i] &+ cur[i - bpp]
      i &+= 1
    end
  end

  private def self.unfilter_up(cur : UInt8*, up : UInt8*, n : Int32) : Nil
    i = 0
    while i < n
      cur[i] = cur[i] &+ up[i]
      i &+= 1
    end
  end

  private def self.unfilter_average(cur : UInt8*, up : UInt8*, n : Int32, bpp : Int32) : Nil
    k = Math.min(bpp, n)
    i = 0
    while i < k
      cur[i] = cur[i] &+ (up[i] >> 1)
      i &+= 1
    end
    while i < n
      cur[i] = cur[i] &+ ((cur[i - bpp].to_u32 &+ up[i]) >> 1).to_u8!
      i &+= 1
    end
  end

  # Paeth of the first *bpp* bytes is the byte above (left and upper left
  # are zero).
  private def self.unfilter_paeth(cur : UInt8*, up : UInt8*, n : Int32, bpp : Int32) : Nil
    k = Math.min(bpp, n)
    i = 0
    while i < k
      cur[i] = cur[i] &+ up[i]
      i &+= 1
    end
    while i < n
      cur[i] = cur[i] &+ paeth(cur[i - bpp].to_i32, up[i].to_i32, up[i - bpp].to_i32).to_u8!
      i &+= 1
    end
  end

  @[AlwaysInline]
  private def self.paeth(a : Int32, b : Int32, c : Int32) : Int32
    pa = (b &- c).abs
    pb = (a &- c).abs
    pc = (a &+ b &- c &- c).abs
    pa <= pb && pa <= pc ? a : (pb <= pc ? b : c)
  end

  private def self.sample(row : Bytes, i : Int32, depth : Int32) : Int32
    case depth
    when  8 then row[i].to_i32
    when 16 then (row[2 * i].to_i32 << 8) | row[2 * i + 1]
    else
      bit = i * depth
      (row[bit >> 3].to_i32 >> (8 - depth - (bit & 7))) & ((1 << depth) - 1)
    end
  end

  private def self.scale8(v : Int32, depth : Int32) : UInt8
    case depth
    when 16 then (v >> 8).to_u8!
    when  8 then v.to_u8!
    else         (v * 255 // ((1 << depth) - 1)).to_u8!
    end
  end

  private def self.be32(b : Bytes, i : Int32) : Int32
    ((b[i].to_u32 << 24) | (b[i + 1].to_u32 << 16) | (b[i + 2].to_u32 << 8) | b[i + 3]).to_i32!
  end

  private def self.be16(b : Bytes, i : Int32) : Int32
    (b[i].to_i32 << 8) | b[i + 1]
  end
end
