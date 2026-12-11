class TermUtil::Terminal
  # The shard's version, the default of `.program_version`.
  VERSION = {{ read_file("#{__DIR__}/../../../shard.yml").lines.select { |l| l.starts_with?("version:") }[0].split(":")[1].strip }}

  # Returns the name of the program that embeds the terminal, "termutil"
  # by default. XTVERSION replies `<name>-term(<version>)`, and
  # `PTY#spawn` sets `TERM_PROGRAM` to it. Set it once at start-up: it
  # holds for every terminal and PTY.
  class_property program_name : String = "termutil"

  # Returns the version of the program that embeds the terminal, which
  # XTVERSION and `TERM_PROGRAM_VERSION` report; `VERSION` by default.
  class_property program_version : String = VERSION

  # The terminfo capabilities XTGETTCAP answers: string values, `true` for
  # booleans. Keys follow the cursor key and keypad modes, so only their
  # normal forms are listed.
  private CAPABILITIES = {
    "TN" => "xterm-256color", "name" => "xterm-256color",
    "Co" => "256", "colors" => "256", "RGB" => "8/8/8",
    "Tc" => true, "am" => true, "bce" => true, "km" => true, "mir" => true,
    "msgr" => true, "xenl" => true, "AX" => true, "XT" => true, "Su" => true,
    "it" => "8", "pairs" => "65536",
    "bel" => "\a", "cr" => "\r", "clear" => "\e[H\e[2J", "ed" => "\e[J", "el" => "\e[K",
    "cup" => "\e[%i%p1%d;%p2%dH", "home" => "\e[H", "civis" => "\e[?25l", "cnorm" => "\e[?12l\e[?25h",
    "smcup" => "\e[?1049h", "rmcup" => "\e[?1049l", "bold" => "\e[1m", "dim" => "\e[2m",
    "sitm" => "\e[3m", "ritm" => "\e[23m", "smul" => "\e[4m", "rmul" => "\e[24m",
    "rev" => "\e[7m", "smso" => "\e[7m", "rmso" => "\e[27m", "invis" => "\e[8m",
    "smxx" => "\e[9m", "rmxx" => "\e[29m", "sgr0" => "\e(B\e[m",
    "setaf" => "\e[%?%p1%{8}%<%t3%p1%d%e%p1%{16}%<%t9%p1%{8}%-%d%e38;5;%p1%d%;m",
    "setab" => "\e[%?%p1%{8}%<%t4%p1%d%e%p1%{16}%<%t10%p1%{8}%-%d%e48;5;%p1%d%;m",
    "setrgbf" => "\e[38:2:%p1%d:%p2%d:%p3%dm", "setrgbb" => "\e[48:2:%p1%d:%p2%d:%p3%dm",
    "Smulx" => "\e[4:%p1%dm", "Setulc" => "\e[58:2:%p1%{65536}%/%d:%p1%{256}%/%{255}%&%d:%p1%{255}%&%dm",
    "Ss" => "\e[%p1%d q", "Se" => "\e[2 q", "Ms" => "\e]52;%p1%s;%p2%s\a",
    "Sync" => "\e[?2026%?%p1%{1}%-%tl%eh%;", "BD" => "\e[?2004l", "BE" => "\e[?2004h",
    "PS" => "\e[200~", "PE" => "\e[201~", "fsl" => "\a", "tsl" => "\e]2;",
    "csr" => "\e[%i%p1%d;%p2%dr", "ind" => "\n", "ri" => "\eM", "ich" => "\e[%p1%d@",
    "dch" => "\e[%p1%dP", "il" => "\e[%p1%dL", "dl" => "\e[%p1%dM", "ech" => "\e[%p1%dX",
    "kbs" => "\x7f", "kcuu1" => "\eOA", "kcud1" => "\eOB", "kcuf1" => "\eOC", "kcub1" => "\eOD",
    "khome" => "\eOH", "kend" => "\eOF", "kich1" => "\e[2~", "kdch1" => "\e[3~",
    "kpp" => "\e[5~", "knp" => "\e[6~", "kf1" => "\eOP", "kf2" => "\eOQ", "kf3" => "\eOR", "kf4" => "\eOS",
    "kf5" => "\e[15~", "kf6" => "\e[17~", "kf7" => "\e[18~", "kf8" => "\e[19~",
    "kf9" => "\e[20~", "kf10" => "\e[21~", "kf11" => "\e[23~", "kf12" => "\e[24~",
  } of String => String | Bool

  # XTVERSION (`CSI > q`): `DCS > | name-term(version) ST`.
  private def xtversion(p : VT::Params) : Nil
    return unless p[0] == 0
    dcs_reply { |io| io << ">|" << Terminal.program_name << "-term(" << Terminal.program_version << ')' }
  end

  # XTGETTCAP (`DCS + q name;… ST`, names in hex): one reply per name,
  # `DCS 1 + r name=value ST` (value in hex, none for booleans) or
  # `DCS 0 + r name ST` for unknown ones.
  private def request_capabilities(data : String) : Nil
    data.split(';').each do |hex|
      name = unhex(hex)
      value = name && CAPABILITIES[name]?
      value = cols.to_s if name.in?("cols", "co")
      value = rows.to_s if name.in?("lines", "li")
      dcs_reply do |io|
        io << (value ? '1' : '0') << "+r" << hex
        if value.is_a?(String)
          io << '='
          io << value.to_slice.hexstring
        end
      end
    end
  end

  # The iTerm2 feature codes (TERM_FEATURES, OSC 1337 Capabilities) that
  # hold whatever the options: 24-bit color (both forms), OSC 52 writes,
  # DECSLRM, mouse, DECSCUSR 0-6, Unicode, the Unicode version, title
  # setting and stack, bracketed paste, focus reports, strikethrough,
  # overline, synchronized output, hyperlinks, notifications, Sixel and
  # progress.
  private FEATURES = {"T3", "Cw", "Lr", "M", "Sc7", "U", "Uw#{UnicodeWidth::UNICODE_VERSION.partition('.')[0]}",
                      "Ts3", "B", "F", "Gs", "Go", "Sy", "H", "No", "Sx", "P"}

  # Returns the features the terminal supports, in iTerm2's feature
  # reporting form (`TERM_FEATURES`, OSC 1337 Capabilities).
  def features : String
    String.build do |io|
      FEATURES.each { |f| io << f }
      io << "Aw" if @options.ambiguous == 2
    end
  end

  # XTGETXRES (`DCS + Q name;… ST`, names in hex): one reply per name,
  # `DCS 1 + R name=value ST` (value in hex) or `DCS 0 + R name ST` for
  # resources it does not know.
  private def request_resources(data : String) : Nil
    data.split(';').each do |hex|
      value = unhex(hex).try { |name| resource(name) }
      dcs_reply do |io|
        io << (value ? '1' : '0') << "+R" << hex
        io << '=' << value.to_slice.hexstring if value
      end
    end
  end

  # The value of xterm's VT100 resource *name*, nil for unknown ones.
  # allowWindowOps follows `Options#report_titles`: xterm guards the title
  # reports (XTWINOPS 20, 21) with it.
  private def resource(name : String) : String?
    case name
    when "termName"  then "xterm-256color"
    when "geometry"  then "#{cols}x#{rows}"
    when "saveLines" then @options.history.to_s
    when "utf8", "wideChars", "allowTitleOps", "allowColorOps", "allowMouseOps",
         "allowPasteControls", "allowTcapOps" then "true"
    when "allowWindowOps"                  then @options.report_titles.to_s
    when "allowFontOps", "allowScrollLock" then "false"
    when "cjkWidth"                        then (@options.ambiguous == 2).to_s
    when "reverseVideo"                    then @modes[Mode::ReverseVideo].to_s
    when "cursorBlink"                     then @modes[Mode::CursorBlink].to_s
    when "foreground"                      then resource_color(Palette::FOREGROUND)
    when "background"                      then resource_color(Palette::BACKGROUND)
    when "cursorColor"                     then resource_color(Palette::CURSOR)
    when "colorBD"                         then resource_color(Palette::SPECIAL_BOLD)
    when "colorUL"                         then resource_color(Palette::SPECIAL_UNDERLINE)
    when "colorBL"                         then resource_color(Palette::SPECIAL_BLINK)
    when "colorRV"                         then resource_color(Palette::SPECIAL_REVERSE)
    when "colorIT"                         then resource_color(Palette::SPECIAL_ITALIC)
    else
      name.lchop?("color").try(&.to_i?).try { |n| resource_color(n.to_u32) if 0 <= n < 256 }
    end
  end

  # Writes color *index* as `#rrggbb`.
  private def resource_color(index : UInt32) : String
    r, g, b = @colors[index]
    String.build do |io|
      io << '#'
      {r, g, b}.each { |v| v.to_s(io, 16, precision: 2) }
    end
  end

  private def unhex(hex : String) : String?
    return unless hex.size.even? && !hex.empty?
    bytes = hex.hexbytes?
    bytes && String.new(bytes)
  end
end
