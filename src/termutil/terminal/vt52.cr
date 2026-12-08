class TermUtil::Terminal
  # An ESC sequence in VT52 mode (DECANM reset).
  private def vt52(final : UInt8) : Nil
    s = @screen
    case final.unsafe_chr
    when 'A' then s.up(1)
    when 'B' then s.down(1)
    when 'C' then s.forward(1)
    when 'D' then s.back(1)
    when 'F' then vt52_graphics(true)
    when 'G' then vt52_graphics(false)
    when 'H' then s.move_to(0, 0)
    when 'I' then s.reverse_index
    when 'J' then s.erase_display(0)
    when 'K' then s.erase_line(0)
    when 'Y' then @vt52_need = 2
    when 'Z' then @output << "\e/Z"
    when '=' then @modes[Mode::NumericKeypad] = true
    when '>' then @modes[Mode::NumericKeypad] = false
    when '<'
      @modes[Mode::Ansi] = true
      damage
    end
  end

  # VT52 graphics: the DEC special graphics in G0.
  private def vt52_graphics(on : Bool) : Nil
    cs = @screen.charsets
    cs[0] = on ? Charset::DECSpecial : Charset::ASCII
    cs.gl = 0
    @screen.charsets = cs
  end

  # Takes *rune* as a coordinate of ESC Y; returns false when none is due.
  private def vt52_address(rune : UInt32) : Bool
    return false if @vt52_need == 0
    v = rune.to_i - 32
    if @vt52_need == 2
      @vt52_row = v
      @vt52_need = 1
    else
      @vt52_need = 0
      @screen.move_to(v.clamp(0, cols - 1), @vt52_row.clamp(0, rows - 1))
    end
    true
  end
end
