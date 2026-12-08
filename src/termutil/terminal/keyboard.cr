class TermUtil::Terminal
  # Progressive enhancements of the kitty keyboard protocol a program
  # turned on (`CSI > flags u`).
  @[Flags]
  enum KeyboardFlags : UInt8
    # Escape codes for Esc and for keys with Alt, Ctrl or Super.
    Disambiguate
    # Repeat and release events.
    ReportEvents
    # Shifted and base layout keys.
    ReportAlternates
    # Every key as an escape code, modifier keys too.
    ReportAll
    # The text of keys, with `ReportAll`.
    ReportText
  end

  # The kitty number and final of each key (`CSI n u`, `CSI 1 ; m A`,
  # `CSI n ~`).
  private KITTY_KEYS = begin
    h = {
      Key::Escape => {27, 'u'}, Key::Return => {13, 'u'}, Key::Tab => {9, 'u'}, Key::BackTab => {9, 'u'},
      Key::Backspace => {127, 'u'}, Key::Insert => {2, '~'}, Key::Delete => {3, '~'},
      Key::Left => {1, 'D'}, Key::Right => {1, 'C'}, Key::Up => {1, 'A'}, Key::Down => {1, 'B'},
      Key::PageUp => {5, '~'}, Key::PageDown => {6, '~'}, Key::Home => {1, 'H'}, Key::End => {1, 'F'},
      Key::CapsLock => {57358, 'u'}, Key::ScrollLock => {57359, 'u'}, Key::NumLock => {57360, 'u'},
      Key::PrintScreen => {57361, 'u'}, Key::Pause => {57362, 'u'}, Key::Menu => {57363, 'u'},
      Key::F1 => {1, 'P'}, Key::F2 => {1, 'Q'}, Key::F3 => {13, '~'}, Key::F4 => {1, 'S'},
      Key::F5 => {15, '~'}, Key::F6 => {17, '~'}, Key::F7 => {18, '~'}, Key::F8 => {19, '~'},
      Key::F9 => {20, '~'}, Key::F10 => {21, '~'}, Key::F11 => {23, '~'}, Key::F12 => {24, '~'},
      Key::KPDecimal => {57409, 'u'}, Key::KPDivide => {57410, 'u'}, Key::KPMultiply => {57411, 'u'},
      Key::KPSubtract => {57412, 'u'}, Key::KPAdd => {57413, 'u'}, Key::KPEnter => {57414, 'u'},
      Key::KPEqual => {57415, 'u'}, Key::KPSeparator => {57416, 'u'}, Key::KPLeft => {57417, 'u'},
      Key::KPRight => {57418, 'u'}, Key::KPUp => {57419, 'u'}, Key::KPDown => {57420, 'u'},
      Key::KPPageUp => {57421, 'u'}, Key::KPPageDown => {57422, 'u'}, Key::KPHome => {57423, 'u'},
      Key::KPEnd => {57424, 'u'}, Key::KPInsert => {57425, 'u'}, Key::KPDelete => {57426, 'u'},
      Key::KPBegin => {1, 'E'},
    }
    # These ranges are consecutive in both numberings.
    (0...23).each { |i| h[Key::F13 + i] = {57376 + i, 'u'} }
    (0...10).each { |i| h[Key::KP0 + i] = {57399 + i, 'u'} }
    (0..(Key::ISOLevel5Shift.value - Key::MediaPlay.value)).each { |i| h[Key::MediaPlay + i] = {57428 + i, 'u'} }
    h
  end

  # Keys whose unmodified press keeps its legacy encoding below `ReportAll`.
  private KITTY_LEGACY = {Key::Return, Key::Tab, Key::Backspace}

  # Flag stacks of the main and alternate screens, the current flags last.
  @kitty_main = [KeyboardFlags::None]
  @kitty_alt = [KeyboardFlags::None]
  # xterm's modifyOtherKeys level (`CSI > 4 ; n m`).
  @modify_other_keys = 0

  # Returns the kitty keyboard flags in effect.
  def keyboard_flags : KeyboardFlags
    kitty_stack.last
  end

  private def kitty_stack : Array(KeyboardFlags)
    @modes[Mode::AltScreen] ? @kitty_alt : @kitty_main
  end

  # CSI > flags u: pushes flags.
  private def kitty_push(p : VT::Params) : Nil
    stack = kitty_stack
    stack.shift if stack.size >= 16
    stack << KeyboardFlags.new((p[0] & 0x1f).to_u8)
  end

  # CSI < n u: pops *n* entries.
  private def kitty_pop(p : VT::Params) : Nil
    stack = kitty_stack
    p[0, 1].times { stack.size > 1 ? stack.pop : (stack[0] = KeyboardFlags::None) }
  end

  # CSI = flags ; mode u: sets (1), adds (2) or removes (3) flags.
  private def kitty_set(p : VT::Params) : Nil
    stack = kitty_stack
    flags = KeyboardFlags.new((p[0] & 0x1f).to_u8)
    stack[-1] = case p[1, 1]
                when 2 then stack.last | flags
                when 3 then stack.last & ~flags
                else        flags
                end
  end

  # CSI ? u: reports the flags.
  private def kitty_query(p : VT::Params) : Nil
    csi_reply { |io| io << '?' << keyboard_flags.value << 'u' }
  end

  # CSI > 4 ; n m: xterm's modifyOtherKeys.
  private def xtmodkeys(p : VT::Params) : Nil
    @modify_other_keys = p[1].clamp(0, 3) if p[0] == 4
  end

  # CSI > 4 n: resets modifyOtherKeys.
  private def xtmodkeys_reset(p : VT::Params) : Nil
    @modify_other_keys = 0 if p[0] == 4
  end

  # The kitty encoding of *ev*; nil for none.
  private def kitty_key(ev : KeyEvent) : Bytes?
    flags = keyboard_flags
    all = flags.report_all?
    action = ev.action
    unless flags.report_events?
      return nil if action.release?
      action = KeyAction::Press
    end
    key = ev.key
    mods = ev.mods & ~Mods::Level3
    if key && (bit = Keys::MODIFIER_KEYS[key]?)
      return nil unless all
      mods = action.release? ? mods & ~bit : mods | bit
    end
    text = ev.text.each_char.any? { |ch| Keys.control?(ch.ord.to_u32) } ? "" : ev.text
    text_key = key.nil? || !text.empty?

    unless all
      if !text.empty? && (mods & ~(Mods::Shift | Keys::LOCKS)).none?
        return action.release? ? nil : text.to_slice
      end
      if key && KITTY_LEGACY.includes?(key)
        return nil if action.release?
        return legacy_key(ev.copy_with(mods: Mods::None)) if (mods & ~Keys::LOCKS).none?
      end
      mods &= ~Keys::LOCKS if text_key
    end

    if key
      return nil unless entry = KITTY_KEYS[key]?
      number, final = entry
    else
      return text.to_slice if ev.code == 0 && !text.empty? && !action.release?
      return nil if ev.code == 0
      number = ev.code.to_i32
      final = 'u'
    end

    m = Keys.mods_param(mods)
    shifted = flags.report_alternates? && key.nil? && mods.shift? && ev.shifted != ev.code ? ev.shifted : 0_u32
    base = flags.report_alternates? && key.nil? && ev.base != ev.code ? ev.base : 0_u32
    with_text = all && flags.report_text? && !text.empty? && !action.release?
    params = m != 1 || !action.press? || with_text

    String.build do |io|
      io << "\e["
      io << number unless final != 'u' && final != '~' && number == 1 && !params
      if final == 'u' && (shifted != 0 || base != 0)
        io << ':'
        io << shifted if shifted != 0
        io << ':' << base if base != 0
      end
      if params
        io << ';' << m
        io << ':' << action.value unless action.press?
        if with_text
          io << ';'
          text.each_char_with_index do |ch, i|
            io << ':' if i > 0
            io << ch.ord
          end
        end
      end
      io << final
    end.to_slice
  end

  # xterm's `CSI 27 ; m ; code ~` for *ev*; nil when the modifyOtherKeys
  # level leaves it to the legacy encoding. Level 1 takes modified keys
  # without a well-known sequence, level 2 every modified key but text
  # keys with Shift alone, level 3 every key.
  private def modify_other(ev : KeyEvent) : Bytes?
    mods = ev.mods & ~Keys::LOCKS
    return nil if mods.none? && @modify_other_keys < 3
    key = ev.key
    code = case key
           when nil         then mods.shift? && ev.shifted != 0 ? ev.shifted : ev.code
           when .return?    then 13_u32
           when .tab?       then 9_u32
           when .back_tab?  then 9_u32
           when .backspace? then @modes[Mode::BackarrowKey] ? 8_u32 : 127_u32
           when .escape?    then 27_u32
           else                  return nil
           end
    return nil if code == 0
    if @modify_other_keys == 1
      if key.nil?
        return nil unless mods.control?
        return nil unless mods.shift? || ev.text.empty? || !Keys.control?(ev.text[0].ord.to_u32)
      else
        return nil if key.back_tab? || (mods & (Mods::Control | Mods::Shift)).none?
      end
    elsif key.nil? && mods == Mods::Shift && @modify_other_keys == 2
      return nil
    end
    mods |= Mods::Shift if key.try(&.back_tab?)
    "\e[27;#{Keys.mods_param(mods)};#{code}~".to_slice
  end
end
