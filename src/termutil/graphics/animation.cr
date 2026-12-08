require "./images"

class TermUtil::Terminal
  # How long a frame shows when the program gives no gap (kitty's default).
  private DEFAULT_GAP = 40

  # The keys a kitty feature query (`a=q,e=<action>`) echoes for each
  # action, in kitty's order: every key here that the query gives with a
  # value other than 0 is supported.
  private FEATURE_KEYS = {
    't' => "tofsvSO", 'T' => "tofsvSOpxywhXYcrCUz", 'q' => "tofsvSO",
    'f' => "tofsvSOxycrzXY", 'p' => "pxywhXYcrCUz", 'd' => "dpxyz",
    'a' => "svrcz", 'c' => "rcxywhXYC",
  }

  # Keys that are supported only with the value 1.
  private FEATURE_ONES = {'C', 'U', 'X'}

  # kitty `a=q,e=<action>`: replies with `e` and the keys of the query that
  # the action supports, so programs can tell which parts of the protocol
  # work.
  private def feature_reply(cmd : GraphicsCommand) : Nil
    return unless cmd.has?('i')
    return if cmd.uint('q') >= 1
    action = cmd.char('e')
    @output << "\e_Gi=" << cmd.uint('i')
    if keys = FEATURE_KEYS[action]?
      @output << ",e=" << action
      keys.each_char do |k|
        next unless cmd.has?(k)
        case k
        when 't', 'o', 'd'
          @output << ',' << k << '=' << cmd.char(k)
        when 'f'
          f = cmd.uint('f')
          @output << ",f=" << f if f.in?(24, 32, 100)
        when 'z'
          @output << ",z=" << cmd.int('z') if cmd.int('z') != 0
        when 's'
          s = cmd.uint('s')
          @output << ",s=" << s if s != 0 && (action != 'a' || s <= 3)
        else
          v = cmd.uint(k)
          next if v == 0 || (FEATURE_ONES.includes?(k) && v != 1)
          @output << ',' << k << '=' << v
        end
      end
    end
    @output << ";OK\e\\"
  end

  # The image an animation command names with `i` or `I`.
  private def animated_image(cmd : GraphicsCommand) : Image
    unless cmd.has?('i') || cmd.has?('I')
      raise GraphicsError.new("EINVAL", "no image id or number")
    end
    image = cmd.has?('i') ? @graphics.images[cmd.uint('i')]? : @graphics.by_number(cmd.uint('I'))
    image || raise GraphicsError.new("ENOENT", "no such image")
  end

  # kitty `a=f`: data for frame `r` of an image (a new frame when `r` is
  # 0 or past the last), drawn at `x`, `y` over frame `c`, the `Y` color
  # or the frame itself when editing; `X=1` replaces instead of blending,
  # `z` is the gap in ms (negative: skipped while playing).
  private def load_frame(cmd : GraphicsCommand, payload : Bytes) : Nil
    image = animated_image(cmd)
    data = load_image_data(cmd, payload)
    data = inflate(data) if cmd.has?('o')
    w, h, pixels = decode_pixels(cmd, data)
    if w > image.width || h > image.height
      raise GraphicsError.new("EINVAL", "frame of #{w}x#{h} larger than the image of #{image.width}x#{image.height}")
    end
    count = image.frames.size
    r = cmd.uint('r').to_i64
    z = cmd.int('z')
    replace = cmd.uint('X') == 1
    x = cmd.uint('x').to_i32!
    y = cmd.uint('y').to_i32!
    if 1 <= r <= count
      index = r.to_i32 - 1
      canvas = image.frames[index].dup
      compose(canvas, image.width, image.height, x, y, pixels, w, 0, 0, w, h, replace)
      image.set_frame(index, canvas)
      image.set_gap(index, Math.max(z, 0)) if z != 0
      @graphics.grew(image, 0)
    else
      c = cmd.uint('c').to_i64
      canvas = if c > 0
                 raise GraphicsError.new("ENOENT", "no frame #{c}") if c > count
                 image.frames[c - 1].dup
               else
                 canvas(image.width, image.height, cmd.uint('Y'))
               end
      compose(canvas, image.width, image.height, x, y, pixels, w, 0, 0, w, h, replace)
      image.add_frame(canvas, z > 0 ? z : z < 0 ? 0 : DEFAULT_GAP)
      index = image.frames.size - 1
      @graphics.grew(image, canvas.size)
    end
    graphics_reply(cmd, "OK", image, index + 1)
  end

  # kitty `a=a`: `s` stops (1), plays while loading (2) or plays (3), `v`
  # sets the loops (1: no end, n: n - 1), `c` shows a frame, `r` with `z`
  # sets a frame's gap.
  private def control_animation(cmd : GraphicsCommand) : Nil
    image = animated_image(cmd)
    count = image.frames.size
    r = cmd.uint('r').to_i64
    z = cmd.int('z')
    image.set_gap(r.to_i32 - 1, Math.max(z, 0)) if 1 <= r <= count && z != 0
    c = cmd.uint('c').to_i64
    image.show(c.to_i32 - 1) if 1 <= c <= count && c - 1 != image.current
    case cmd.uint('s')
    when 1 then image.animation = Image::Animation::Stopped
    when 2 then image.animation = Image::Animation::Loading
    when 3 then image.animation = Image::Animation::Running
    end
    image.loops = cmd.uint('v').to_i32! - 1 if cmd.uint('v') > 0
    @graphics.changed
  end

  # kitty `a=c`: draws the `w` x `h` rectangle at `X`, `Y` of frame `r`
  # onto frame `c` at `x`, `y`; `C=1` replaces instead of blending.
  private def compose_frames(cmd : GraphicsCommand) : Nil
    image = animated_image(cmd)
    count = image.frames.size
    r = cmd.uint('r').to_i64
    c = cmd.uint('c').to_i64
    raise GraphicsError.new("ENOENT", "no source frame #{r}") unless 1 <= r <= count
    raise GraphicsError.new("ENOENT", "no destination frame #{c}") unless 1 <= c <= count
    w = cmd.has?('w') && cmd.uint('w') > 0 ? cmd.uint('w').to_i64 : image.width.to_i64
    h = cmd.has?('h') && cmd.uint('h') > 0 ? cmd.uint('h').to_i64 : image.height.to_i64
    dx, dy = cmd.uint('x').to_i64, cmd.uint('y').to_i64
    sx, sy = cmd.uint('X').to_i64, cmd.uint('Y').to_i64
    if dx + w > image.width || dy + h > image.height
      raise GraphicsError.new("EINVAL", "the destination rectangle is out of bounds")
    end
    if sx + w > image.width || sy + h > image.height
      raise GraphicsError.new("EINVAL", "the source rectangle is out of bounds")
    end
    if r == c && Math.max(sx, dx) < Math.min(sx, dx) + w && Math.max(sy, dy) < Math.min(sy, dy) + h
      raise GraphicsError.new("EINVAL", "the rectangles overlap in the same frame")
    end
    canvas = image.frames[c - 1].dup
    compose(canvas, image.width, image.height, dx.to_i32, dy.to_i32, image.frames[r - 1], image.width,
      sx.to_i32, sy.to_i32, w.to_i32, h.to_i32, cmd.uint('C') == 1)
    image.set_frame(c.to_i32 - 1, canvas)
    @graphics.grew(image, 0)
    graphics_reply(cmd, "OK", image)
  end

  # kitty `d=f`: deletes frame `r` (default the first, at most the last)
  # of an image; `d=F` deletes an image that has a single frame.
  private def delete_frame(cmd : GraphicsCommand, free : Bool) : Nil
    return unless cmd.has?('i') || cmd.has?('I')
    image = cmd.has?('i') ? @graphics.images[cmd.uint('i')]? : @graphics.by_number(cmd.uint('I'))
    return unless image
    count = image.frames.size
    if count == 1
      @graphics.remove_image(image) if free
      return
    end
    index = (cmd.uint('r').to_i64.clamp(1_i64, count.to_i64) - 1).to_i32
    size = image.frames[index].size
    image.delete_frame(index)
    @graphics.grew(image, -size)
  end

  # A *width* x *height* canvas of *color* (`0xRRGGBBAA`).
  private def canvas(width : Int32, height : Int32, color : UInt32) : Bytes
    pixels = Bytes.new(width * height * 4)
    return pixels if color == 0
    px = StaticArray[(color >> 24).to_u8!, (color >> 16).to_u8!, (color >> 8).to_u8!, color.to_u8!]
    (width * height).times { |i| px.to_slice.copy_to(pixels + i * 4) }
    pixels
  end

  # Draws the *w* x *h* pixels at *sx*, *sy* of *src* (rows *sw* wide)
  # onto *dst* (*dw* x *dh*) at *dx*, *dy*, clipped to *dst*: copied when
  # *replace*, else blended over.
  private def compose(dst : Bytes, dw : Int32, dh : Int32, dx : Int32, dy : Int32, src : Bytes, sw : Int32,
                      sx : Int32, sy : Int32, w : Int32, h : Int32, replace : Bool) : Nil
    w = Math.min(w, dw - dx)
    h = Math.min(h, dh - dy)
    return if w <= 0 || h <= 0
    h.times do |row|
      d = ((dy + row) * dw + dx) * 4
      s = ((sy + row) * sw + sx) * 4
      if replace
        src[s, w * 4].copy_to(dst[d, w * 4])
        next
      end
      w.times do |i|
        blend(dst, d + i * 4, src, s + i * 4)
      end
    end
  end

  # Blends the straight RGBA pixel at *s* of *src* over the one at *d* of
  # *dst*.
  private def blend(dst : Bytes, d : Int32, src : Bytes, s : Int32) : Nil
    sa = src[s + 3].to_i32
    return if sa == 0
    if sa == 255
      src[s, 4].copy_to(dst[d, 4])
      return
    end
    da = dst[d + 3].to_i32
    under = da * (255 - sa)
    out = sa * 255 + under
    3.times do |k|
      dst[d + k] = ((src[s + k].to_i32 * sa * 255 + dst[d + k].to_i32 * under) // out).to_u8
    end
    dst[d + 3] = ((out + 127) // 255).to_u8
  end
end
