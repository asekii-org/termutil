require "./types"

module TermUtil
  enum Key
    Up
    Down
    Left
    Right
    Home
    End
    Insert
    Delete
    PageUp
    PageDown
    Backspace
    Return
    BackTab
    KPHome
    KPUp
    KPDown
    KPLeft
    KPRight
    KPPageUp
    KPBegin
    KPEnd
    KPPageDown
    KPInsert
    KPDelete
    KPMultiply
    KPAdd
    KPEnter
    KPSubtract
    KPDecimal
    KPDivide
    KP0
    KP1
    KP2
    KP3
    KP4
    KP5
    KP6
    KP7
    KP8
    KP9
    F1
    F2
    F3
    F4
    F5
    F6
    F7
    F8
    F9
    F10
    F11
    F12
    F13
    F14
    F15
    F16
    F17
    F18
    F19
    F20
    F21
    F22
    F23
    F24
    F25
    F26
    F27
    F28
    F29
    F30
    F31
    F32
    F33
    F34
    F35
    Escape
    Tab
    CapsLock
    ScrollLock
    NumLock
    PrintScreen
    Pause
    Menu
    KPEqual
    KPSeparator
    MediaPlay
    MediaPause
    MediaPlayPause
    MediaReverse
    MediaStop
    MediaFastForward
    MediaRewind
    MediaTrackNext
    MediaTrackPrevious
    MediaRecord
    LowerVolume
    RaiseVolume
    MuteVolume
    LeftShift
    LeftControl
    LeftAlt
    LeftSuper
    LeftHyper
    LeftMeta
    RightShift
    RightControl
    RightAlt
    RightSuper
    RightHyper
    RightMeta
    ISOLevel3Shift
    ISOLevel5Shift
  end

  # Modifier state, in the bit order of the X11 state mask.
  @[Flags]
  enum Mods : UInt8
    Shift
    CapsLock
    Control
    Alt
    NumLock
    Hyper
    Super
    Level3
  end

  # Kind of a key event, numbered as in the kitty keyboard protocol.
  enum KeyAction : UInt8
    Press   = 1
    Repeat  = 2
    Release = 3
  end

  # A key event: *key* (nil for a text key), *code* (code point without
  # modifiers), *mods* (locks included), *text* typed, *shifted* and *base*
  # code points (0: unknown).
  record KeyEvent, key : Key? = nil, code : Rune = 0_u32, mods : Mods = Mods::None,
    action : KeyAction = KeyAction::Press, text : String = "", shifted : Rune = 0_u32, base : Rune = 0_u32 do
    # Modifiers that make a key a command rather than text.
    COMMAND_MODS = Mods::Control | Mods::Super | Mods::Hyper

    # Returns the text this event types, nil for releases, events without
    # text and keys held with a `COMMAND_MODS` modifier.
    def text_input : String?
      text unless action.release? || text.empty? || (mods & COMMAND_MODS) != Mods::None
    end
  end

  # Key tables shared by keyboard handling.
  module Keys
    # The modifier each modifier key sets (`Mods::None`: none reported).
    MODIFIER_KEYS = {
      Key::LeftShift => Mods::Shift, Key::RightShift => Mods::Shift,
      Key::LeftControl => Mods::Control, Key::RightControl => Mods::Control,
      Key::LeftAlt => Mods::Alt, Key::RightAlt => Mods::Alt,
      Key::LeftSuper => Mods::Super, Key::RightSuper => Mods::Super,
      Key::LeftHyper => Mods::Hyper, Key::RightHyper => Mods::Hyper,
      Key::LeftMeta => Mods::None, Key::RightMeta => Mods::None,
      Key::ISOLevel3Shift => Mods::None, Key::ISOLevel5Shift => Mods::None,
    }

    # The lock modifiers.
    LOCKS = Mods::CapsLock | Mods::NumLock

    # Bit of each modifier in the kitty and xterm modifier parameter (which
    # is 1 + the bits).
    MOD_BITS = {
      {Mods::Shift, 1}, {Mods::Alt, 2}, {Mods::Control, 4}, {Mods::Super, 8},
      {Mods::Hyper, 16}, {Mods::CapsLock, 64}, {Mods::NumLock, 128},
    }

    # The modifier parameter of *mods* (1 + their bits).
    def self.mods_param(mods : Mods) : Int32
      bits = 0
      MOD_BITS.each { |(mod, bit)| bits |= bit if mods.includes?(mod) }
      bits + 1
    end

    # The modifiers of modifier parameter *param*.
    def self.mods_of(param : Int32) : Mods
      bits = Math.max(param - 1, 0)
      mods = Mods::None
      MOD_BITS.each { |(mod, bit)| mods |= mod if bits & bit != 0 }
      mods
    end

    # :nodoc:
    def self.control?(c : Rune) : Bool
      c <= 0x1f || c == 0x7f || 0x80 <= c <= 0x9f
    end
  end
end

