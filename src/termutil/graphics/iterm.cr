require "base64"
require "./decoder"

class TermUtil::Terminal
  # The most base64 bytes a file sent in parts (OSC 1337 `MultipartFile`)
  # collects; past it the file is dropped.
  private ITERM_FILE_LIMIT = 1 << 26

  # The arguments and the data so far of a file sent in parts.
  @iterm_file : {String, IO::Memory}? = nil

  # OSC 1337 `File=<args>:<base64>`: shows an inline image at the cursor.
  private def iterm_file(arg : String) : Nil
    args, colon, data = arg.partition(':')
    show_iterm_file(args, data) unless colon.empty?
  end

  # OSC 1337 `MultipartFile=<args>`: starts a file whose data follows in
  # `FilePart=<base64>` sequences up to `FileEnd`.
  private def iterm_multipart(args : String) : Nil
    @iterm_file = {args, IO::Memory.new}
  end

  # OSC 1337 `FilePart=<base64>`.
  private def iterm_part(data : String) : Nil
    return unless file = @iterm_file
    if file[1].size + data.bytesize > ITERM_FILE_LIMIT
      @iterm_file = nil
    else
      file[1] << data
    end
  end

  # OSC 1337 `FileEnd`.
  private def iterm_file_end : Nil
    return unless file = @iterm_file
    @iterm_file = nil
    show_iterm_file(file[0], file[1].to_s)
  end

  # Shows the file *data* (base64) holds as *args* (`key=value;…`) say:
  # `inline=1` shows it (else nothing happens: there are no downloads),
  # `width`/`height` size it (`N` cells, `Npx`, `N%` of the screen,
  # `auto`), `preserveAspectRatio=0` stretches it and `doNotMoveCursor=1`
  # leaves the cursor where it is. Images that cannot be decoded are
  # dropped.
  private def show_iterm_file(args : String, data : String) : Nil
    opts = {} of String => String
    args.split(';') do |pair|
      key, _, value = pair.partition('=')
      opts[key] = value unless key.empty?
    end
    return unless opts["inline"]? == "1"
    bytes = Base64.decode(data) rescue return
    return unless picture = decode_file(bytes)
    keep = opts["preserveAspectRatio"]? != "0"
    cw, ch = @cell_pixels
    w, h = iterm_size(picture.width, picture.height, iterm_length(opts["width"]?, cw, cols),
      iterm_length(opts["height"]?, ch, rows), keep)
    image = Image.new(@graphics.new_id, 0_u32, picture.width, picture.height, picture.frames[0])
    if picture.frames.size > 1
      image.set_gap(0, Math.max(picture.delays[0], 1))
      (1...picture.frames.size).each do |i|
        image.add_frame(picture.frames[i], Math.max(picture.delays[i], 1))
      end
      image.animation = Image::Animation::Running
    end
    @graphics.add(image)
    place_image(image, cols: (w + cw - 1) // cw, rows: (h + ch - 1) // ch, still: opts["doNotMoveCursor"]? == "1",
      contain: keep)
  end

  # Decodes an image file: PNG here, anything else with `image_decoder`.
  # Nil when neither can, or the frames do not match the size.
  private def decode_file(data : Bytes) : DecodedImage?
    picture = if png = PNG.decode(data)
                DecodedImage.new(png.width, png.height, [png.rgba], [0])
              else
                Terminal.image_decoder.try &.call(data)
              end
    return unless picture
    w, h = picture.width, picture.height
    return unless w > 0 && h > 0 && !picture.frames.empty? && picture.delays.size == picture.frames.size
    size = w.to_i64 * h * 4
    return if size * picture.frames.size > Graphics::LIMIT
    return unless picture.frames.all? { |f| f.size == size }
    picture
  rescue
    nil
  end

  # The pixels a `width`/`height` argument asks for: *spec* is `N` cells
  # of *cell* pixels, `Npx`, `N%` of *cells* cells, or `auto` (nil).
  private def iterm_length(spec : String?, cell : Int32, cells : Int32) : Int32?
    return if spec.nil? || spec.empty? || spec == "auto"
    n = if spec.ends_with?("px")
          spec[0...-2].to_i?
        elsif spec.ends_with?('%')
          spec[0...-1].to_i?.try { |pct| (pct.to_i64 * cells * cell // 100).to_i32 }
        else
          spec.to_i?.try { |c| (c.to_i64 * cell).clamp(0_i64, Int32::MAX.to_i64).to_i32 }
        end
    n if n && n > 0
  end

  # The size in pixels an image of *iw* x *ih* shows at, given the asked
  # *w* and *h* (nil: auto). With *keep* an auto side follows the other's
  # scale; an image with neither is shown as is, narrowed to the screen.
  private def iterm_size(iw : Int32, ih : Int32, w : Int32?, h : Int32?, keep : Bool) : {Int32, Int32}
    if w && h
      {w, h}
    elsif w
      {w, keep ? Math.max(1, (ih.to_i64 * w // iw).to_i32) : ih}
    elsif h
      {keep ? Math.max(1, (iw.to_i64 * h // ih).to_i32) : iw, h}
    else
      limit = cols * @cell_pixels[0]
      iw > limit ? {limit, Math.max(1, (ih.to_i64 * limit // iw).to_i32)} : {iw, ih}
    end
  end
end
