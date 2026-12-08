class TermUtil::Terminal
  # The final of cursor and editing keys sent as `CSI final` or `SS3 final`.
  private CURSOR_KEYS = {Key::Up => 'A', Key::Down => 'B', Key::Right => 'C', Key::Left => 'D',
                         Key::Home => 'H', Key::End => 'F', Key::KPUp => 'A', Key::KPDown => 'B',
                         Key::KPRight => 'C', Key::KPLeft => 'D', Key::KPHome => 'H', Key::KPEnd => 'F',
                         Key::KPBegin => 'E'}

  # The number of keys sent as `CSI n ~`.
  private TILDE_KEYS = {Key::Insert => 2, Key::Delete => 3, Key::PageUp => 5, Key::PageDown => 6,
                        Key::KPInsert => 2, Key::KPDelete => 3, Key::KPPageUp => 5, Key::KPPageDown => 6,
                        Key::F5 => 15, Key::F6 => 17, Key::F7 => 18, Key::F8 => 19, Key::F9 => 20,
                        Key::F10 => 21, Key::F11 => 23, Key::F12 => 24, Key::F13 => 25, Key::F14 => 26,
                        Key::F15 => 28, Key::F16 => 29, Key::F17 => 31, Key::F18 => 32, Key::F19 => 33,
                        Key::F20 => 34}

  # F1-F4: `SS3 P` to `SS3 S`.
  private PF_KEYS = {Key::F1 => 'P', Key::F2 => 'Q', Key::F3 => 'R', Key::F4 => 'S'}

  # Keypad keys: the character in numeric mode and the final of `SS3 final`
  # in application mode.
  private KEYPAD = {Key::KP0 => {'0', 'p'}, Key::KP1 => {'1', 'q'}, Key::KP2 => {'2', 'r'},
                    Key::KP3 => {'3', 's'}, Key::KP4 => {'4', 't'}, Key::KP5 => {'5', 'u'},
                    Key::KP6 => {'6', 'v'}, Key::KP7 => {'7', 'w'}, Key::KP8 => {'8', 'x'},
                    Key::KP9 => {'9', 'y'}, Key::KPDecimal => {'.', 'n'}, Key::KPSeparator => {',', 'l'},
                    Key::KPSubtract => {'-', 'm'}, Key::KPAdd => {'+', 'k'}, Key::KPMultiply => {'*', 'j'},
                    Key::KPDivide => {'/', 'o'}, Key::KPEqual => {'=', 'X'}, Key::KPEnter => {'\r', 'M'}}

  # Sends the key *event* to the program, in the kitty keyboard protocol
  # when the program asked for it. Returns false when it sends nothing
  # (releases and modifier keys unless asked for, a locked keyboard).
  def key(event : KeyEvent) : Bool
    return false if event.action.repeat? && !@modes[Mode::Autorepeat]
    return false if @modes[Mode::KeyboardLock]
    if event.action.press?
      @input_at = Time.instant
      dismiss_program_statuses
    end
    bytes = if keyboard_flags.none?
              return false if event.action.release?
              (modify_other(event) if @modify_other_keys > 0) || legacy_key(event)
            else
              kitty_key(event)
            end
    return false unless bytes
    if bytes.size == 1 && @modes[Mode::TermiosSignals] && @signal_key.try(&.call(bytes[0]))
      return true
    end
    send(bytes)
    true
  end

  @signal_key : (UInt8 -> Bool)? = nil

  # Sets the block that turns a one-byte key into a signal while the
  # program asks for it (mode 19997): given the byte, it returns whether it
  # sent a signal instead. `PTY#signal_for_key` does this for a PTY.
  def on_signal_key(&block : UInt8 -> Bool) : Nil
    @signal_key = block
  end

  # Types *text* as if it came from the keyboard.
  def text(text : String) : Nil
    return if @modes[Mode::KeyboardLock] || text.empty?
    send(text.to_slice)
  end

  # Sends pasted *text*, bracketed when the program asked (mode 2004).
  def paste(text : String) : Nil
    return if @modes[Mode::KeyboardLock]
    return paste_event(text) if @modes[Mode::PasteEvents]
    clean = text.gsub("\e[201~", "").gsub(/\r?\n/, "\r")
    if @modes[Mode::BracketedPaste]
      send("\e[200~#{clean}\e[201~".to_slice)
    else
      send(clean.to_slice)
    end
  end

  # Reports a focus change when the program asked (mode 1004).
  def focus(focused : Bool) : Nil
    @focused = focused
    dismiss_program_statuses if focused
    @output << (focused ? "\e[I" : "\e[O") if @modes[Mode::FocusEvents]
  end

  private def send(bytes : Bytes) : Nil
    @output.write(bytes)
    feed(bytes) unless @modes[Mode::SendReceive]
  end

  # The bytes the key *e* sends, nil for none.
  private def legacy_key(e : KeyEvent) : Bytes?
    k = e.key
    mods = e.mods & ~Keys::LOCKS
    m = Keys.mods_param(mods)
    vt52 = !@modes[Mode::Ansi]
    if k
      return nil if Keys::MODIFIER_KEYS.has_key?(k)
      if (n = udk_number(k)) && mods.shift? && (bytes = @udk[n]?)
        return bytes
      end
      if f = CURSOR_KEYS[k]?
        return "\e#{f}".to_slice if vt52
        return csi_key(f, m) if m > 1
        return (@modes[Mode::CursorKeys] ? "\eO#{f}" : "\e[#{f}").to_slice
      end
      if f = PF_KEYS[k]?
        return "\e#{f}".to_slice if vt52
        return m > 1 ? csi_key(f, m) : "\eO#{f}".to_slice
      end
      if n = TILDE_KEYS[k]?
        return (m > 1 ? "\e[#{n};#{m}~" : "\e[#{n}~").to_slice
      end
      if pair = KEYPAD[k]?
        if @modes[Mode::NumericKeypad] && !mods.num_lock?
          return (vt52 ? "\e?#{pair[1]}" : "\eO#{pair[1]}").to_slice
        end
        return newline if pair[0] == '\r'
        return pair[0].to_s.to_slice
      end
      case k
      when .return?   then return newline
      when .tab?      then return (mods.shift? ? "\e[Z" : "\t").to_slice
      when .back_tab? then return "\e[Z".to_slice
      when .escape?   then return alt(mods, Bytes[0x1b])
      when .backspace?
        bs = @modes[Mode::BackarrowKey] ^ mods.control?
        return alt(mods, Bytes[bs ? 0x08_u8 : 0x7f_u8])
      end
      return nil
    end
    text = e.text
    code = e.code
    if mods.control? && code != 0
      if c = control_byte(code)
        return alt(mods, Bytes[c])
      end
    end
    text = code.unsafe_chr.to_s if text.empty? && code != 0 && !Keys.control?(code)
    return nil if text.empty?
    alt(mods, text.to_slice)
  end

  private def csi_key(final : Char, m : Int32) : Bytes
    "\e[1;#{m}#{final}".to_slice
  end

  private def newline : Bytes
    (@modes[Mode::Newline] ? "\r\n" : "\r").to_slice
  end

  # *bytes* after ESC when Alt is held.
  private def alt(mods : Mods, bytes : Bytes) : Bytes
    return bytes unless mods.alt?
    buf = Bytes.new(bytes.size + 1)
    buf[0] = 0x1b_u8
    bytes.copy_to(buf + 1)
    buf
  end

  # The C0 control Ctrl with *code* sends, nil for none.
  private def control_byte(code : UInt32) : UInt8?
    case code
    when 'a'.ord..'z'.ord          then (code - 'a'.ord + 1).to_u8
    when '@'.ord, ' '.ord, '2'.ord then 0_u8
    when '['.ord, '3'.ord          then 0x1b_u8
    when '\\'.ord, '4'.ord         then 0x1c_u8
    when ']'.ord, '5'.ord          then 0x1d_u8
    when '^'.ord, '6'.ord, '~'.ord then 0x1e_u8
    when '_'.ord, '7'.ord, '/'.ord then 0x1f_u8
    when '8'.ord, '?'.ord          then 0x7f_u8
    end
  end

  # The DECUDK number of function key *k* (F6-F20 are 17-34).
  private def udk_number(k : Key) : Int32?
    TILDE_KEYS[k]? if Key::F6 <= k <= Key::F20
  end
end
