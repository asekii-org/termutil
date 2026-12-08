require "base64"
require "compress/zlib"
require "./images"

class TermUtil::Terminal
  # Writes the images of a terminal as kitty graphics commands, so a
  # `#capture` with *images* recreates them in the terminal it feeds.
  #
  # Every command is quiet (`q=2`) and carries the pixels as zlib-compressed
  # RGBA in chunks. The private key `K` says what kitty cannot: bit
  # `K_CONTAIN` places the image keeping its aspect ratio (iTerm2 images),
  # bit `K_ANONYMOUS` keeps an image out of the id table (sixel images).

  private K_CONTAIN   = 1_u32
  private K_ANONYMOUS = 2_u32

  # The base64 characters of one chunk; a multiple of 4.
  private REPLAY_CHUNK = 1 << 20

  # Writes every stored image with its frames and animation state, then
  # the virtual placements.
  protected def write_images(io : IO) : Nil
    @graphics.images.each_value { |image| write_image(io, image) }
    @graphics.virtual.each do |v|
      io << "\e_Ga=p,U=1,q=2,i=" << v.image.id
      io << ",p=" << v.id unless v.id == 0
      io << ",c=" << v.cols << ",r=" << v.rows
      write_source(io, v.source)
      io << "\e\\"
    end
  end

  # Writes the placements anchored at row *index* of *list*, at their
  # columns, leaving the cursor where it was.
  protected def write_placements(io : IO, list : PageList, index : Int32) : Nil
    @graphics.placements.each do |p|
      next unless p.list.same?(list) && p.index == index
      io << "\e7\e[" << p.col + 1 << 'G'
      if p.image.id == 0
        flags = K_ANONYMOUS
        flags |= K_CONTAIN if p.contain?
        write_pixels(io, "a=T,q=2,K=#{flags}", p.image, p.image.frames[0]) do
          write_place(io, p)
        end
      else
        io << "\e_Ga=p,q=2,i=" << p.image.id
        io << ",p=" << p.id unless p.id == 0
        io << ",K=" << K_CONTAIN if p.contain?
        write_place(io, p)
        io << "\e\\"
      end
      io << "\e8"
    end
  end

  private def write_image(io : IO, image : Image) : Nil
    keys = "a=t,q=2,i=#{image.id}"
    keys += ",I=#{image.number}" unless image.number == 0
    write_pixels(io, keys, image, image.frames[0]) { }
    id = image.id
    (1...image.frames.size).each do |n|
      gap = image.gaps[n]
      write_pixels(io, "a=f,q=2,i=#{id},X=1,z=#{gap > 0 ? gap : -1}", image, image.frames[n]) { }
    end
    io << "\e_Ga=a,q=2,i=" << id << ",r=1,z=" << image.gaps[0] << "\e\\" if image.gaps[0] > 0
    return if image.frames.size == 1 && image.animation.stopped? && image.loops == 0
    state = case image.animation
            in .stopped? then 1
            in .loading? then 2
            in .running? then 3
            end
    io << "\e_Ga=a,q=2,i=" << id << ",c=" << image.current + 1
    io << ",s=" << state << ",v=" << image.loops + 1 << "\e\\"
  end

  # Writes a command with *keys* that sends *pixels*, the size of
  # *image*; the block adds keys to the first chunk.
  private def write_pixels(io : IO, keys : String, image : Image, pixels : Bytes, &) : Nil
    packed = IO::Memory.new
    Compress::Zlib::Writer.open(packed, Compress::Deflate::BEST_SPEED) { |z| z.write(pixels) }
    data = Base64.strict_encode(packed.to_slice)
    at = 0
    first = true
    loop do
      chunk = data[at, REPLAY_CHUNK]
      at += chunk.bytesize
      more = at < data.bytesize
      io << "\e_G"
      if first
        io << keys << ",f=32,o=z,s=" << image.width << ",v=" << image.height
        yield
        first = false
      else
        io << "q=2"
      end
      io << ",m=1" if more
      io << ';' << chunk << "\e\\"
      break unless more
    end
  end

  private def write_place(io : IO, p : Placement) : Nil
    io << ",c=" << p.cols << ",r=" << p.rows
    write_source(io, p.source)
    x, y = p.offset
    io << ",X=" << x unless x == 0
    io << ",Y=" << y unless y == 0
    io << ",z=" << p.z unless p.z == 0
    io << ",C=1"
  end

  private def write_source(io : IO, source : {Int32, Int32, Int32, Int32}) : Nil
    x, y, w, h = source
    io << ",x=" << x << ",y=" << y << ",w=" << w << ",h=" << h
  end
end
