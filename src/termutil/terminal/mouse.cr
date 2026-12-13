class TermUtil::Terminal
  # What a mouse report is about.
  enum MouseAction
    Press
    Release
    Motion
    # The pointer entered the terminal.
    Enter
    # The pointer left the terminal.
    Leave
  end

  # The tracking modes; one is on at a time.
  private TRACKING = {Mode::MouseX10, Mode::MouseButtons, Mode::MouseDrag, Mode::MouseMotion}

  # Presses this close in time and pixels (half a cell's height) count as one
  # multiple click.
  private CLICK_TIME = 500.milliseconds

  private SERIAL_MAX = 2147483647

  # Detailed mouse reports (5523): the last serial, when the mode came on,
  # the buttons whose press went out (button n is bit n - 1), whether the
  # pointer is inside, whether a leave waits for the buttons to go up, the
  # cell and pixel of the last report, the last press (button, time, pixel,
  # count), each button's press count and the scrolled pixels not reported yet.
  @mouse_serial = 0
  @mouse_epoch = Time.instant
  @mouse_held = 0
  @mouse_inside = false
  @mouse_leave = false
  @mouse_at = {0, 0, 0, 0}
  @mouse_press = {0, Time.instant, 0, 0, 0}
  @mouse_counts = StaticArray(Int32, 5).new(1)
  @scroll_rest = {0.0, 0.0}
  # the cell of the last report in the cell forms: motion within it is
  # not reported again, as xterm does
  @mouse_cell : {Int32, Int32}? = nil

  # Returns whether the program asked for Shift with its mouse reports
  # (XTSHIFTESCAPE 1). Off (0, the default), the host keeps Shift and the
  # mouse for itself, to select text, and reports only without Shift.
  getter? shift_to_program = false

  # XTSHIFTESCAPE: 0 and 1; xterm's 2 and 3 (what its resources allow)
  # are ignored.
  private def xtshiftescape(p : VT::Params) : Nil
    @shift_to_program = p[0] == 1 if p[0] <= 1
  end

  # Returns whether the program wants mouse reports.
  def mouse_tracking? : Bool
    TRACKING.any? { |m| @modes[m] }
  end

  # Reports the mouse *action* of *button* (1-5: left, middle, right, back,
  # forward; 0 none) at column *col*, row *row* (from 0) with *mods*.
  # *held* says whether a button is down during motion. *pixel* is the
  # pointer's position in pixels from the screen's top left corner (the
  # cell's corner when nil). Returns whether a report went out.
  #
  # `MouseAction::Leave` goes out in the SGR pixel and detailed forms only;
  # the detailed form reports `MouseAction::Enter` on its own before the
  # first event. Motion within the cell of the last report goes out only
  # in those two forms.
  def mouse(action : MouseAction, button : Int32, col : Int32, row : Int32, mods : Mods = Mods::None,
            held : Bool = false, pixel : {Int32, Int32}? = nil) : Bool
    return false unless mouse_tracking?
    px, py = pixel || corner(col, row)
    return detailed(action, button, col, row, px, py, mods) if detailed?
    x10 = @modes[Mode::MouseX10]
    case action
    in .enter?
      return false
    in .leave?
      return false unless @modes[Mode::MouseSgrPixels]
      return legacy(256 + 32 + 3 + mod_bits(mods), false, col, row, px, py)
    in .press?
      return false unless 1 <= button <= (x10 ? 3 : 5)
    in .release?
      return false if x10
    in .motion?
      return false unless @modes[Mode::MouseMotion] || (@modes[Mode::MouseDrag] && held)
      return false if @mouse_cell == {col, row} && !@modes[Mode::MouseSgrPixels]
    end
    @mouse_cell = {col, row}
    code = case button
           when 1..3 then button - 1
           when 4, 5 then 128 + button - 4
           else           3
           end
    code = 3 if action.release? && !sgr?
    code += 32 if action.motion?
    code += mod_bits(mods) unless x10
    legacy(code, action.release?, col, row, px, py)
  end

  # Reports scrolling by *dx* columns and *dy* rows (right and down
  # positive) at column *col*, row *row* with *mods*; *pixel* as for
  # `#mouse`. Returns whether a report went out.
  def mouse_scroll(col : Int32, row : Int32, dx : Float64, dy : Float64, mods : Mods = Mods::None,
                   pixel : {Int32, Int32}? = nil) : Bool
    return false unless mouse_tracking?
    px, py = pixel || corner(col, row)
    if detailed?
      cw, ch = @cell_pixels
      sx = @scroll_rest[0] + dx * cw
      sy = @scroll_rest[1] + dy * ch
      ix = sx.trunc.to_i
      iy = sy.trunc.to_i
      @scroll_rest = {sx - ix, sy - iy}
      return false if ix == 0 && iy == 0
      enter(col, row, px, py, mods) unless @mouse_inside
      # Pixel units, unknown source, no phase, no flags.
      return detailed_event(4, col, row, px, py, mods) do |io|
        io << ';'
        signed(io, ix)
        io << ';'
        signed(io, iy)
        io << ";2;0;0;0"
      end
    end
    sent = false
    lines = dy.round.to_i
    cols = dx.round.to_i
    bits = @modes[Mode::MouseX10] ? 0 : mod_bits(mods)
    lines.abs.times { sent = legacy((lines < 0 ? 64 : 65) + bits, false, col, row, px, py) || sent }
    cols.abs.times { sent = legacy((cols < 0 ? 66 : 67) + bits, false, col, row, px, py) || sent }
    sent
  end

  private def detailed? : Bool
    @modes[Mode::MouseDetailed] && !@modes[Mode::MouseX10]
  end

  private def sgr? : Bool
    @modes[Mode::MouseSgr] || @modes[Mode::MouseSgrPixels]
  end

  private def corner(col : Int32, row : Int32) : {Int32, Int32}
    {col * @cell_pixels[0], row * @cell_pixels[1]}
  end

  private def mod_bits(mods : Mods) : Int32
    (mods.shift? ? 4 : 0) + (mods.alt? ? 8 : 0) + (mods.control? ? 16 : 0)
  end

  # Writes a report of button *code* in the encoding the program chose.
  private def legacy(code : Int32, release : Bool, col : Int32, row : Int32, px : Int32, py : Int32) : Bool
    x = col + 1
    y = row + 1
    if @modes[Mode::MouseSgrPixels]
      @output << "\e[<" << code << ';' << Math.max(px, 0) + 1 << ';' << Math.max(py, 0) + 1 << (release ? 'm' : 'M')
    elsif @modes[Mode::MouseSgr]
      @output << "\e[<" << code << ';' << x << ';' << y << (release ? 'm' : 'M')
    elsif @modes[Mode::MouseUrxvt]
      @output << "\e[" << code + 32 << ';' << x << ';' << y << 'M'
    elsif @modes[Mode::MouseUtf8]
      return false if x > 2015 || y > 2015 || code > 2015
      @output << "\e[M" << (code + 32).unsafe_chr << (x + 32).unsafe_chr << (y + 32).unsafe_chr
    else
      return false if x > 223 || y > 223 || code > 223
      @output << "\e[M"
      @output.write_byte((code + 32).to_u8)
      @output.write_byte((x + 32).to_u8)
      @output.write_byte((y + 32).to_u8)
    end
    true
  end

  private def detailed(action : MouseAction, button : Int32, col : Int32, row : Int32, px : Int32, py : Int32,
                       mods : Mods) : Bool
    if action.leave?
      return false unless @mouse_inside
      return !(@mouse_leave = true) if @mouse_held != 0
      return leave(mods)
    end
    entered = @mouse_inside ? false : enter(col, row, px, py, mods)
    bit = 1 <= button <= 5 ? 1 << (button - 1) : 0
    case action
    in .enter?, .leave?
      entered
    in .press?
      return entered if bit == 0
      @mouse_held |= bit
      count = click_count(button, px, py)
      @mouse_counts[button - 1] = count
      detailed_event(1, col, row, px, py, mods) { |io| io << ';' << button << ';' << count }
    in .release?
      return entered if bit == 0 || @mouse_held & bit == 0
      @mouse_held &= ~bit
      detailed_event(2, col, row, px, py, mods) { |io| io << ';' << button << ';' << @mouse_counts[button - 1] }
      leave(mods) if @mouse_held == 0 && @mouse_leave
      true
    in .motion?
      return entered unless @modes[Mode::MouseMotion] || (@modes[Mode::MouseDrag] && @mouse_held != 0)
      return entered if @mouse_at[2] == px && @mouse_at[3] == py
      detailed_event(3, col, row, px, py, mods) { }
    end
  end

  private def enter(col : Int32, row : Int32, px : Int32, py : Int32, mods : Mods) : Bool
    @mouse_inside = true
    detailed_event(5, col, row, px, py, mods) { }
  end

  private def leave(mods : Mods) : Bool
    @mouse_inside = false
    @mouse_leave = false
    col, row, px, py = @mouse_at
    detailed_event(6, col, row, px, py, mods) { }
  end

  private def click_count(button : Int32, px : Int32, py : Int32) : Int32
    now = Time.instant
    last, at, lx, ly, count = @mouse_press
    near = (px - lx).abs <= @cell_pixels[1] // 2 && (py - ly).abs <= @cell_pixels[1] // 2
    count = last == button && now - at <= CLICK_TIME && near ? count + 1 : 1
    @mouse_press = {button, now, px, py, count}
    count
  end

  # Writes `CSI > type : serial ; x ; y ; px ; py ; buttons ; mods ; t` and
  # what the block adds, then `M`.
  private def detailed_event(type : Int32, col : Int32, row : Int32, px : Int32, py : Int32, mods : Mods,
                             & : IO ->) : Bool
    @mouse_at = {col, row, px, py}
    @mouse_serial = @mouse_serial >= SERIAL_MAX ? 1 : @mouse_serial + 1
    t = Time.instant - @mouse_epoch
    @output << "\e[>" << type << ':' << @mouse_serial << ';' << col + 1 << ';' << row + 1 << ';'
    signed(@output, px)
    @output << ';'
    signed(@output, py)
    @output << ';' << @mouse_held << ';' << Keys.mods_param(mods) << ';' << t.to_i << ':' << t.nanoseconds // 1000
    yield @output
    @output << 'M'
    true
  end

  # Writes *n*, a negative one as its magnitude with sub-parameter 1.
  private def signed(io : IO, n : Int32) : Nil
    n < 0 ? (io << -n << ":1") : (io << n)
  end

  # Forgets the buttons, the pointer and the click state when tracking
  # changes; the detailed form's clock starts over when it comes on.
  private def mouse_reset(detailed_on : Bool = false) : Nil
    @mouse_epoch = Time.instant if detailed_on
    @mouse_held = 0
    @mouse_inside = false
    @mouse_leave = false
    @mouse_press = {0, Time.instant, 0, 0, 0}
    @scroll_rest = {0.0, 0.0}
    @mouse_cell = nil
  end
end
