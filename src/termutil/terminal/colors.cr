class TermUtil::Terminal
  # The colors of a terminal: the 256 palette entries and the default
  # foreground, background and cursor (`Palette::FOREGROUND`,
  # `Palette::BACKGROUND`, `Palette::CURSOR`). Each is the program's change
  # (OSC 4, 10, 11, 12), else the embedder's default, else the xterm color.
  class Colors
    @set = {} of UInt32 => Palette::RGB
    @defaults = {} of UInt32 => Palette::RGB

    # Returns the color of *index*.
    def [](index : UInt32) : Palette::RGB
      @set[index]? || @defaults[index]? || Colors.xterm(index)
    end

    # Returns the color the program gave *index*, nil when it gave none.
    def changed?(index : UInt32) : Palette::RGB?
      @set[index]?
    end

    # Returns whether the program changed any color.
    def changed? : Bool
      !@set.empty?
    end

    # Sets the embedder's color of *index*, used until the program sets one.
    def set_default(index : UInt32, rgb : Palette::RGB) : Nil
      @defaults[index] = rgb
    end

    protected def set(index : UInt32, rgb : Palette::RGB) : Nil
      @set[index] = rgb
    end

    protected def reset(index : UInt32) : Nil
      @set.delete(index)
    end

    protected def reset_all : Nil
      @set.clear
    end

    protected def snapshot : Hash(UInt32, Palette::RGB)
      @set.dup
    end

    protected def restore(set : Hash(UInt32, Palette::RGB)) : Nil
      @set = set.dup
    end

    # The xterm color of *index*.
    protected def self.xterm(index : UInt32) : Palette::RGB
      case index
      when 0...16   then Palette.parse(Palette::COLORS[index]) || {0_u8, 0_u8, 0_u8}
      when 16...256 then Palette.cube(index.to_i)
      else
        spec = Palette::EXTRA_COLORS[index - 256]? || Palette::EXTRA_COLORS[2]
        (spec && Palette.parse(spec)) || {0_u8, 0_u8, 0_u8}
      end
    end
  end

  # Returns the terminal's colors.
  getter colors = Colors.new

  # The colors OSC 10 to 19 (and the specs after them) set; xterm's 13-16
  # and 18 (pointer and Tektronix colors) are skipped.
  private DYNAMIC_COLORS = {10 => Palette::FOREGROUND, 11 => Palette::BACKGROUND, 12 => Palette::CURSOR,
                            17 => Palette::SELECTION_BACKGROUND, 19 => Palette::SELECTION_FOREGROUND}

  # The slots of the color stack (XTPUSHCOLORS, OSC 30001).
  private COLOR_SLOTS = 10

  @color_slots = Array(Hash(UInt32, Palette::RGB)?).new(COLOR_SLOTS, nil)
  @color_top = 0

  # OSC 4: sets or reports palette entries, `n;spec` pairs.
  private def osc_palette(arg : String, bell : Bool) : Nil
    parts = arg.split(';')
    changed = false
    parts.each_slice(2) do |pair|
      next unless pair.size == 2
      next unless (n = pair[0].to_i?) && 0 <= n < 256
      changed |= color_spec(n.to_u32, 4, n.to_s, pair[1], bell)
    end
    colors_changed if changed
  end

  # The special colors of OSC 5 and 105: bold, underline, blink, reverse
  # and italic.
  private SPECIAL_COLORS = 5

  # OSC 5: sets or reports the special colors, `c;spec` pairs with *c* 0-4.
  private def osc_special(arg : String, bell : Bool) : Nil
    changed = false
    arg.split(';').each_slice(2) do |pair|
      next unless pair.size == 2
      next unless (c = pair[0].to_i?) && 0 <= c < SPECIAL_COLORS
      changed |= color_spec(Palette::SPECIAL_BOLD + c, 5, c.to_s, pair[1], bell)
    end
    colors_changed if changed
  end

  # OSC 10, 11, 12, 17, 19: the default and selection colors, each spec
  # after the first for the next number.
  private def osc_dynamic(code : Int32, arg : String, bell : Bool) : Nil
    changed = false
    arg.split(';').each_with_index do |spec, i|
      n = code + i
      break if n > 19
      next unless index = DYNAMIC_COLORS[n]?
      changed |= color_spec(index, n, nil, spec, bell)
    end
    colors_changed if changed
  end

  # The named colors of OSC 21.
  private NAMED_COLORS = {
    "foreground" => Palette::FOREGROUND, "background" => Palette::BACKGROUND,
    "selection_background" => Palette::SELECTION_BACKGROUND,
    "selection_foreground" => Palette::SELECTION_FOREGROUND,
    "cursor" => Palette::CURSOR, "cursor_text" => Palette::REVERSE_CURSOR,
  }

  # OSC 21 (kitty color control): `key=spec` sets, `key=?` asks, `key=`
  # or `key` resets; keys are the names above or palette numbers. One reply
  # answers every question, unknown keys as `unknown=base64(key)`.
  private def osc_color_control(arg : String, bell : Bool) : Nil
    replies = [] of {String, String}
    changed = false
    arg.each_char.select { |c| c.ascii? && c.printable? }.join.split(';').each do |rec|
      key, sep, val = rec.partition('=')
      next if key.empty?
      index = NAMED_COLORS[key]? || key.to_u32?.try { |n| n if n < 256 }
      unless index
        replies << {"unknown", Base64.strict_encode(key)}
        next
      end
      if val == "?"
        r, g, b = @colors[index]
        replies << {key, "rgb:%02x/%02x/%02x" % {r, g, b}}
      elsif !sep.empty? && !val.empty?
        if rgb = Palette.parse(val.partition('@')[0])
          @colors.set(index, rgb)
          changed = true
        end
      else
        @colors.reset(index)
        changed = true
      end
    end
    colors_changed if changed
    return if replies.empty?
    osc_reply(bell) do |io|
      io << "21"
      replies.each { |k, v| io << ';' << k << '=' << v }
    end
  end

  # Applies or answers *spec* for color *index*; returns whether it changed.
  private def color_spec(index : UInt32, code : Int32, label : String?, spec : String, bell : Bool) : Bool
    if spec == "?"
      r, g, b = @colors[index]
      osc_reply(bell) do |io|
        io << code << ';'
        io << label << ';' if label
        io << "rgb:"
        {r, g, b}.each_with_index do |v, i|
          io << '/' if i > 0
          (v.to_i * 257).to_s(io, 16, precision: 4)
        end
      end
      false
    elsif rgb = Palette.parse(spec)
      @colors.set(index, rgb)
      true
    else
      false
    end
  end

  # OSC 104 and 105 (no indices: all), 110, 111, 112, 117, 119.
  private def osc_reset_colors(code : Int32, arg : String) : Nil
    case code
    when 104
      if arg.empty?
        256.times { |i| @colors.reset(i.to_u32) }
      else
        arg.split(';').each { |n| (i = n.to_i?) && 0 <= i < 256 && @colors.reset(i.to_u32) }
      end
    when 105
      if arg.empty?
        SPECIAL_COLORS.times { |c| @colors.reset(Palette::SPECIAL_BOLD + c) }
      else
        arg.split(';').each { |n| (c = n.to_i?) && 0 <= c < SPECIAL_COLORS && @colors.reset(Palette::SPECIAL_BOLD + c) }
      end
    when 110 then @colors.reset(Palette::FOREGROUND)
    when 111 then @colors.reset(Palette::BACKGROUND)
    when 112 then @colors.reset(Palette::CURSOR)
    when 117 then @colors.reset(Palette::SELECTION_BACKGROUND)
    when 119 then @colors.reset(Palette::SELECTION_FOREGROUND)
    end
    colors_changed
  end

  # XTPUSHCOLORS (`CSI Ps # P`), OSC 30001: saves the program's colors in
  # slot *Ps* (1-10), or above the top one.
  private def xtpushcolors(p : VT::Params) : Nil
    push_colors(p.given?(0) ? p[0] : @color_top + 1)
  end

  # XTPOPCOLORS (`CSI Ps # Q`), OSC 30101: restores the colors of slot *Ps*,
  # or of the top one, and drops it.
  private def xtpopcolors(p : VT::Params) : Nil
    pop_colors(p.given?(0) ? p[0] : @color_top)
  end

  # XTREPORTCOLORS (`CSI # R`): reports the top slot and how many are used.
  private def xtreportcolors(p : VT::Params) : Nil
    csi_reply { |io| io << '?' << @color_top << ';' << @color_slots.count(&.itself) << "#Q" }
  end

  private def push_colors(slot : Int32) : Nil
    return unless 1 <= slot <= COLOR_SLOTS
    @color_slots[slot - 1] = @colors.snapshot
    @color_top = slot
  end

  private def pop_colors(slot : Int32) : Nil
    return unless 1 <= slot <= COLOR_SLOTS
    return unless set = @color_slots[slot - 1]
    @color_slots[slot - 1] = nil
    @color_top = slot - 1 if slot == @color_top
    @colors.restore(set)
    colors_changed
  end

  private def clear_color_stack : Nil
    @color_slots.fill(nil)
    @color_top = 0
  end

  private def colors_changed : Nil
    @events << Event::ColorsChanged.new
    damage
    @dark = dark? # programs are not told of their own changes
  end

  # Writes an OSC reply ended like the request (BEL or ST).
  private def osc_reply(bell : Bool, & : IO ->) : Nil
    @c1 ? @output.write_byte(0x9d_u8) : @output << "\e]"
    yield @output
    if bell
      @output << '\a'
    else
      @c1 ? @output.write_byte(0x9c_u8) : @output << "\e\\"
    end
  end
end
