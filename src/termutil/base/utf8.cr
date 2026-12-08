require "./types"

# :nodoc:
module TermUtil::UTF8
  INVALID = 0xFFFD_u32
  SIZE    =          4

  BYTE = StaticArray[0x80_u8, 0x00_u8, 0xC0_u8, 0xE0_u8, 0xF0_u8]
  MASK = StaticArray[0xC0_u8, 0x80_u8, 0xE0_u8, 0xF0_u8, 0xF8_u8]
  MIN  = StaticArray[0_u32, 0_u32, 0x80_u32, 0x800_u32, 0x10000_u32]
  MAX  = StaticArray[0x10FFFF_u32, 0x7F_u32, 0x7FF_u32, 0xFFFF_u32, 0x10FFFF_u32]

  def self.decode(c : Bytes) : {Int32, Rune}
    decode(c.to_unsafe, c.size)
  end

  def self.decode(c : UInt8*, size : Int32) : {Int32, Rune}
    return {0, INVALID} if size <= 0
    b = c[0]
    return {1, b.to_u32} if b < 0x80
    if b < 0xC0
      return {1, INVALID}
    elsif b < 0xE0
      len = 2
      u = (b & 0x1F).to_u32
    elsif b < 0xF0
      len = 3
      u = (b & 0x0F).to_u32
    elsif b < 0xF8
      len = 4
      u = (b & 0x07).to_u32
    else
      return {1, INVALID}
    end
    j = 1
    while j < len
      return {0, INVALID} if j >= size
      d = c[j]
      return {j, INVALID} if d & 0xC0 != 0x80
      u = (u << 6) | (d & 0x3F)
      j += 1
    end
    u = INVALID if u < MIN.to_unsafe[len] || u > 0x10FFFF || (0xD800 <= u <= 0xDFFF)
    {len, u}
  end

  # The character at *index* of *bytes* and the index after it; a sequence
  # cut short by the end of *bytes* is one `INVALID`.
  def self.next(bytes : Bytes, index : Int32) : {Rune, Int32}
    rest = bytes.size - index
    len, u = decode(bytes.to_unsafe + index, rest)
    {u, index + (len > 0 ? len : rest)}
  end

  def self.encode(u : Rune, buf : Bytes) : Int32
    u, len = validate(u, 0)
    return 0 if len > SIZE
    i = len - 1
    while i != 0
      buf[i] = encode_byte(u, 0)
      u >>= 6
      i -= 1
    end
    buf[0] = encode_byte(u, len)
    len
  end

  def self.encode(u : Rune, io : IO) : Nil
    buf = uninitialized StaticArray(UInt8, 4)
    n = encode(u, buf.to_slice)
    io.write(buf.to_slice[0, n])
  end

  private def self.encode_byte(u : Rune, i : Int32) : UInt8
    (BYTE[i].to_u32 | (u & ~MASK[i].to_u32)).to_u8!
  end

  private def self.validate(u : Rune, i : Int32) : {Rune, Int32}
    u = INVALID if !(MIN[i] <= u <= MAX[i]) || (0xD800 <= u <= 0xDFFF)
    i = 1
    while u > MAX[i]
      i += 1
    end
    {u, i}
  end
end
