module TermUtil
  class Terminal
    # An image file decoded for an inline image (OSC 1337 `File=`): frames
    # of *width* x *height* straight RGBA, rows top first, each shown for
    # its delay in milliseconds while the image plays.
    record DecodedImage, width : Int32, height : Int32, frames : Array(Bytes), delays : Array(Int32)

    # Returns the decoder for inline images that are not PNG, which the
    # terminal decodes itself; nil drops them. It returns nil for data it
    # cannot decode; animated images play with the delays it returns.
    class_property image_decoder : Proc(Bytes, DecodedImage?)? = nil
  end
end
