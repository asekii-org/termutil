# Glyph protocol (APC 25a1): programs register vector glyphs (`vg`) for
# code points U+100000-U+1003FF; every cell showing one draws it.
class TermUtil::Terminal
  # The code points glyphs can be registered for.
  private GLYPH_BLOCK = 0x100000_u32..0x1003ff_u32

  # :nodoc:
  # Whether the terminal answers the glyph protocol; set by a view that
  # draws `#glyphs`, so a headless terminal ignores it.
  property? glyph_protocol = false

  # :nodoc:
  # The glossary: registered glyphs by code point. Changes in place.
  getter glyphs = {} of UInt32 => Glyphs::Vector

  # :nodoc:
  # Changes with each registration or clear.
  getter glyphs_generation = 0_u64

  # One request: APC body `25a1;<verb>[;key=value]...[;payload]`.
  private def glyph_dispatch(data : Bytes) : Nil
    return unless glyph_protocol?
    fields = String.new(data[5..]).split(';')
    verb = fields.shift? || return
    case verb
    when "s" then glyph_reply("s;fmt=vg")
    when "q" then glyph_query(glyph_keys(fields))
    when "r"
      payload = fields.pop? || ""
      glyph_register(glyph_keys(fields), payload)
    when "c" then glyph_clear(glyph_keys(fields))
    end
  end

  private def glyph_keys(fields : Array(String)) : Hash(String, String)
    keys = {} of String => String
    fields.each do |f|
      k, eq, v = f.partition('=')
      keys[k] ||= v unless eq.empty?
    end
    keys
  end

  # A code point in hex, nil when invalid or a surrogate.
  private def glyph_cp(hex : String) : UInt32?
    return unless 0 < hex.size <= 6 && hex.each_char.all?(&.hex?)
    cp = hex.to_u32(16)
    cp <= 0x10ffff && !(0xd800 <= cp <= 0xdfff) ? cp : nil
  end

  private def glyph_query(keys : Hash(String, String)) : Nil
    if g = keys["grapheme"]?
      return glyph_reply(keys.has_key?("cp") ? "q;reason=malformed_query" : "q;grapheme=#{g.downcase};reason=unsupported")
    end
    hex = keys["cp"]? || return glyph_reply("q;reason=malformed_query")
    cp = glyph_cp(hex) || return glyph_reply("q;reason=malformed_query")
    glyph_reply("q;cp=#{cp.to_s(16)};status=#{@glyphs.has_key?(cp) ? "glossary" : ""}")
  end

  private def glyph_register(keys : Hash(String, String), payload : String) : Nil
    reply = glyph_reply_level(keys)
    hex = keys["cp"]? || ""
    cp = glyph_cp(hex)
    echo = cp.try(&.to_s(16)) || hex.downcase
    reason = if cp.nil? || !GLYPH_BLOCK.includes?(cp)
               Glyphs::Reason::OutOfNamespace
             elsif (keys["fmt"]? || "glyf") != "vg"
               Glyphs::Reason::UnsupportedFormat
             else
               glyph_parse(cp, keys, payload)
             end
    if reason
      glyph_reply("r;cp=#{echo};status=1;reason=#{reason.code}") if reply > 0
    else
      glyph_reply("r;cp=#{echo};status=0") if reply == 1
    end
  end

  # Registers the `vg` glyph for *cp*; the reason it fails.
  private def glyph_parse(cp : UInt32, keys : Hash(String, String), payload : String) : Glyphs::Reason?
    width = case keys["width"]?
            when nil, "1" then 1
            when "2"      then 2
            else               return Glyphs::Reason::MalformedPayload
            end
    vec = Glyphs::Vector.parse(payload.to_slice, keys["vb"]?, keys["fit"]?, keys["align"]?, width)
    @glyphs[cp] = vec
    @glyphs_generation &+= 1
    nil
  rescue e : Glyphs::Error
    e.reason
  end

  private def glyph_clear(keys : Hash(String, String)) : Nil
    reply = glyph_reply_level(keys)
    unless hex = keys["cp"]?
      clear_glyphs
      return glyph_reply("c;status=0") if reply == 1
      return
    end
    cp = glyph_cp(hex)
    echo = cp.try(&.to_s(16)) || hex.downcase
    unless cp && GLYPH_BLOCK.includes?(cp)
      return glyph_reply("c;cp=#{echo};status=1;reason=out_of_namespace") if reply > 0
      return
    end
    @glyphs_generation &+= 1 if @glyphs.delete(cp)
    glyph_reply("c;cp=#{echo};status=0") if reply == 1
  end

  # `reply`: 0 nothing, 1 everything, 2 failures only.
  private def glyph_reply_level(keys : Hash(String, String)) : Int32
    case keys["reply"]?
    when "0" then 0
    when "2" then 2
    else          1
    end
  end

  # Empties the glossary (`c` without `cp`, RIS).
  private def clear_glyphs : Nil
    return if @glyphs.empty?
    @glyphs.clear
    @glyphs_generation &+= 1
  end

  private def glyph_reply(body : String) : Nil
    @output << "\e_25a1;" << body << "\e\\"
  end
end
