class TermUtil::Terminal
  # Builds `#csi` from entries of private marker, intermediates, final
  # and the method taking the parameters.
  private macro csi_table(*entries)
    private def csi(p : VT::Params, key : UInt32) : Nil
      case key
      {% for e in entries %}
        {% iv = 0 %}
        {% for c in e[1].chars %}
          {% iv = iv * 256 + c.ord %}
        {% end %}
        {% pv = e[0] == "" ? 0 : e[0].chars[0].ord - 0x3b %}
      when {{ pv * 16777216 + iv * 256 + e[2].ord }}_u32 then {{ e[3].id }}(p)
      {% end %}
      end
    end
  end

  # Builds `#esc_key` from entries of intermediates, final and method.
  private macro esc_table(*entries)
    private def esc_key(key : UInt32) : Nil
      case key
      {% for e in entries %}
        {% iv = 0 %}
        {% for c in e[0].chars %}
          {% iv = iv * 256 + c.ord %}
        {% end %}
      when {{ iv * 256 + e[1].ord }}_u32 then {{ e[2].id }}
      {% end %}
      end
    end
  end

  csi_table(
    {"", "", '@', :ich}, {"", " ", '@', :sl}, {"", "", 'A', :cuu}, {"", " ", 'A', :sr},
    {"", "", 'B', :cud}, {"", "", 'C', :cuf}, {"", "", 'D', :cub}, {"", "", 'E', :cnl},
    {"", "", 'F', :cpl}, {"", "", 'G', :cha}, {"", "", 'H', :cup}, {"", "", 'I', :cht},
    {"", "", 'J', :ed}, {"?", "", 'J', :decsed}, {"", "", 'K', :el}, {"?", "", 'K', :decsel},
    {"", "", 'L', :il}, {"", "", 'M', :dl}, {"", "", 'P', :dch}, {"", " ", 'P', :ppa},
    {"", " ", 'Q', :ppr}, {"", " ", 'R', :ppb}, {"", "", 'S', :su}, {"", "", 'T', :sd}, {"", "+", 'T', :sd_history},
    {"", "", 'U', :np}, {"", "", 'V', :pp}, {"?", "", 'W', :decst8c}, {"", "", 'X', :ech},
    {"", "", 'Z', :cbt}, {"", "", '`', :hpa}, {"", "", 'a', :hpr}, {"", "", 'b', :rep},
    {"", "", 'c', :da1}, {">", "", 'c', :da2}, {"=", "", 'c', :da3}, {"", "", 'd', :vpa},
    {"", "", 'e', :vpr}, {"", "", 'f', :cup}, {"", "", 'g', :tbc}, {"", "", 'h', :sm},
    {"?", "", 'h', :decset}, {"", "", 'l', :rm}, {"?", "", 'l', :decrst}, {"", "", 'm', :sgr},
    {"", "", 'n', :dsr}, {"?", "", 'n', :decdsr}, {"", "!", 'p', :decstr}, {"", "\"", 'p', :decscl},
    {"", "$", 'p', :decrqm}, {"?", "$", 'p', :decrqm_dec}, {"", "\"", 'q', :decsca},
    {"", " ", 'q', :decscusr}, {">", "", 'q', :xtversion}, {">", " ", 'q', :multi_cursor}, {"", "", 'r', :decstbm}, {"", "$", 'r', :deccara},
    {"", "", 's', :decslrm}, {"", "", 't', :window_ops}, {"", "$", 't', :decrara},
    {"", "", 'u', :scorc}, {"", "$", 'u', :decrqtsr}, {"", "&", 'u', :decrqupss},
    {"", "$", 'v', :deccra}, {"", "\"", 'v', :decrqde}, {"", "$", 'w', :decrqpsr},
    {"", "$", 'x', :decfra}, {"", "*", 'x', :decsace}, {"", "*", 'y', :decrqcra},
    {"", "$", 'z', :decera}, {"", "$", '{', :decsera}, {"", "$", '|', :decscpp},
    {"", "*", '|', :decsnls}, {"", "'", '}', :decic}, {"", "'", '~', :decdc},
    {"", "$", '}', :decsasd}, {"", "$", '~', :decssdt},
    {">", "", 'u', :kitty_push}, {"<", "", 'u', :kitty_pop}, {"=", "", 'u', :kitty_set}, {"?", "", 'u', :kitty_query},
    {">", "", 'm', :xtmodkeys}, {">", "", 'n', :xtmodkeys_reset}, {"?", "", 'S', :xtsmgraphics},
    {"?", "", 's', :xtsave}, {"?", "", 'r', :xtrestore},
    {"", "#", 'P', :xtpushcolors}, {"", "#", 'Q', :xtpopcolors}, {"", "#", 'R', :xtreportcolors},
    {"", "#", '{', :xtpushsgr}, {"", "#", 'p', :xtpushsgr}, {"", "#", '}', :xtpopsgr}, {"", "#", 'q', :xtpopsgr},
    {"", " ", 'p', :decsscls},
    {"", "", 'q', :decll}, {"", " ", 't', :decswbv}, {"", " ", 'u', :decsmbv},
    {">", "", 'T', :xtrmtitle}, {">", "", 't', :xtsmtitle}, {">", "", 's', :xtshiftescape},
    {"", "#", 'y', :xtchecksum}, {"", "#", '|', :xtreportsgr},
  )

  esc_table(
    {"", '7', :decsc}, {"", '8', :decrc}, {"", '=', :deckpam}, {"", '>', :deckpnm},
    {"", 'D', :ind}, {"", 'E', :nel}, {"", 'H', :hts}, {"", 'M', :ri}, {"", 'N', :ss2},
    {"", 'O', :ss3}, {"", 'c', :ris}, {"", '6', :decbi}, {"", '9', :decfi}, {"", 'n', :ls2},
    {"", 'o', :ls3}, {"", '~', :ls1r}, {"", '}', :ls2r}, {"", '|', :ls3r}, {"", 'Z', :decid},
    {"#", '3', :decdhl_top}, {"#", '4', :decdhl_bottom}, {"#", '5', :decswl}, {"#", '6', :decdwl},
    {"#", '8', :decaln}, {" ", 'F', :s7c1t}, {" ", 'G', :s8c1t},
  )

  # Designates a character set (SCS), or runs the ESC sequence's entry.
  private def esc(inter : UInt32, final : UInt8) : Nil
    first = inter > 0xff ? (inter >> 8) : inter
    second = inter > 0xff ? (inter & 0xff) : 0_u32
    g = "()*+-./".index(first.unsafe_chr)
    return esc_key((inter << 8) | final) unless g && first != 0
    set96 = g >= 4
    slot = set96 ? g - 3 : g
    key = (second.to_i << 8) | final
    set = set96 ? Charsets::DESIGNATE_96[key]? : Charsets::DESIGNATE_94[key]?
    return unless set
    set = @upss if set.dec_supplemental? && final == '<'.ord
    cs = @screen.charsets
    cs[slot] = set
    @screen.charsets = cs
  end
end
