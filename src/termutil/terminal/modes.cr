module TermUtil
  class Terminal
    # Terminal modes, set and reset with SM/RM (ANSI) and DECSET/DECRST
    # (DEC private). `Terminal#mode?` reads them.
    enum Mode
      # KAM (2): the keyboard is locked.
      KeyboardLock
      # IRM (4): printing inserts instead of replacing.
      Insert
      # SRM (12): no local echo; reset, typed input also shows.
      SendReceive
      # LNM (20): LF, VT and FF also return; Return sends CR LF.
      Newline
      # DECCKM (?1): cursor keys send application sequences.
      CursorKeys
      # DECANM (?2): ANSI mode; reset, the terminal is a VT52.
      Ansi
      # DECCOLM (?3): 132 columns.
      Columns132
      # DECSCLM (?4): smooth scrolling.
      SmoothScroll
      # DECSCNM (?5): reverse video.
      ReverseVideo
      # DECOM (?6): cursor positions are relative to the margins.
      Origin
      # DECAWM (?7): text wraps at the right margin.
      Autowrap
      # DECARM (?8): held keys repeat.
      Autorepeat
      # (?9): mouse presses are reported (X10).
      MouseX10
      # (?12): the cursor blinks.
      CursorBlink
      # DECPFF (?18): print form feed.
      PrintFormFeed
      # DECPEX (?19): print extent is the whole screen.
      PrintExtent
      # DECTCEM (?25): the cursor shows.
      CursorVisible
      # (?40): DECCOLM may change the columns.
      AllowColumns
      # DECNRCM (?42): national replacement character sets.
      NationalCharsets
      # (?45): backspace at the left margin goes to the end of the row above.
      ReverseWrap
      # DECHCCM (?60): horizontal cursor coupling.
      HorizontalCoupling
      # DECVCCM (?61): vertical cursor coupling.
      VerticalCoupling
      # DECPCCM (?64): the page shown follows the cursor's page.
      PageCoupling
      # DECNKM (?66): the keypad sends application sequences.
      NumericKeypad
      # DECBKM (?67): Backspace sends BS instead of DEL.
      BackarrowKey
      # DECKBUM (?68): the keyboard is used for data processing.
      KeyboardUsage
      # DECLRMM (?69): left and right margins.
      LeftRightMargins
      # DECXRLM (?73): transmit rate limiting.
      TransmitRateLimit
      # DECKPM (?81): keys send position reports.
      KeyPosition
      # DECNCSM (?95): DECCOLM does not clear the screen.
      NoClearOnColumns
      # DECRLCM (?96): cursor goes right to left.
      RightToLeftCopy
      # DECCRTSM (?97): CRT saver.
      CrtSaver
      # DECARSM (?98): automatic resize.
      AutoResize
      # DECMCM (?99): modem control.
      ModemControl
      # DECAAM (?100): automatic answerback.
      AutoAnswerback
      # DECCANSM (?101): conceal answerback message.
      ConcealAnswerback
      # DECNULM (?102): NUL is ignored.
      IgnoreNull
      # DECHDPXM (?103): half duplex.
      HalfDuplex
      # DECESKM (?104): secondary keyboard language.
      SecondaryKeyboard
      # DECOSCNM (?106): overscan.
      Overscan
      # DECSDM (?80): sixel images go to the top left and do not scroll.
      SixelDisplay
      # (?1000): mouse presses and releases are reported.
      MouseButtons
      # (?1002): mouse motion with a button held is reported.
      MouseDrag
      # (?1003): all mouse motion is reported.
      MouseMotion
      # (?1004): focus changes are reported.
      FocusEvents
      # (?1005): mouse reports in UTF-8.
      MouseUtf8
      # (?1006): mouse reports in SGR form.
      MouseSgr
      # (?1007): the wheel sends cursor keys on the alternate screen.
      AlternateScroll
      # (?1015): mouse reports in urxvt form.
      MouseUrxvt
      # (?1016): mouse reports in SGR form with pixel positions; the
      # pointer leaving is reported too.
      MouseSgrPixels
      # (?5523): detailed mouse reports (kitty): serials, pixel positions,
      # held buttons, times, click counts, scroll details, enter and leave.
      MouseDetailed
      # (?1047, ?1049, ?47): the alternate screen shows.
      AltScreen
      # (?2004): pastes are bracketed.
      BracketedPaste
      # (?2026): output is held until the update ends.
      SynchronizedOutput
      # (?2031): color scheme changes are reported (`CSI ? 997 ; 1|2 n`).
      ColorSchemeReports
      # (?2033): the window being shown or hidden is reported
      # (`CSI ? 997 ; 1|2 n` in the visibility form).
      VisibilityReports
      # (?2048): size changes are reported in band (`CSI 48 ; … t`).
      InBandResize
      # (?2501): the program asks for bidirectional text to be laid out
      # automatically.
      BidiAutodetect
      # (?5522): pastes go through the extended clipboard protocol (OSC 5522).
      PasteEvents
      # (?19997): the terminal handles the interrupt, quit and suspend keys
      # itself instead of the program.
      TermiosSignals
      # (?1070): each sixel image starts from the default color registers;
      # reset, images share theirs.
      SixelPrivateColors
      # (?8452): after a sixel image the cursor goes right of it on its
      # last row, not below it.
      SixelCursorRight
    end

    # :nodoc:
    # The number, kind and power-on value of each mode. Modes 47, 1047,
    # 1048 and 1049 are handled on their own.
    MODES = {
      {Mode::KeyboardLock, false, 2, false}, {Mode::Insert, false, 4, false},
      {Mode::SendReceive, false, 12, true}, {Mode::Newline, false, 20, false},
      {Mode::CursorKeys, true, 1, false}, {Mode::Ansi, true, 2, true},
      {Mode::Columns132, true, 3, false}, {Mode::SmoothScroll, true, 4, false},
      {Mode::ReverseVideo, true, 5, false}, {Mode::Origin, true, 6, false},
      {Mode::Autowrap, true, 7, true}, {Mode::Autorepeat, true, 8, true},
      {Mode::MouseX10, true, 9, false}, {Mode::CursorBlink, true, 12, false},
      {Mode::PrintFormFeed, true, 18, false}, {Mode::PrintExtent, true, 19, true},
      {Mode::CursorVisible, true, 25, true}, {Mode::AllowColumns, true, 40, true},
      {Mode::NationalCharsets, true, 42, false}, {Mode::ReverseWrap, true, 45, false},
      {Mode::HorizontalCoupling, true, 60, false}, {Mode::VerticalCoupling, true, 61, true},
      {Mode::PageCoupling, true, 64, true}, {Mode::NumericKeypad, true, 66, false},
      {Mode::BackarrowKey, true, 67, false}, {Mode::KeyboardUsage, true, 68, false},
      {Mode::LeftRightMargins, true, 69, false}, {Mode::TransmitRateLimit, true, 73, false},
      {Mode::KeyPosition, true, 81, false}, {Mode::SixelDisplay, true, 80, false}, {Mode::NoClearOnColumns, true, 95, false},
      {Mode::RightToLeftCopy, true, 96, false}, {Mode::CrtSaver, true, 97, false},
      {Mode::AutoResize, true, 98, false}, {Mode::ModemControl, true, 99, false},
      {Mode::AutoAnswerback, true, 100, false}, {Mode::ConcealAnswerback, true, 101, false},
      {Mode::IgnoreNull, true, 102, true}, {Mode::HalfDuplex, true, 103, false},
      {Mode::SecondaryKeyboard, true, 104, false}, {Mode::Overscan, true, 106, false},
      {Mode::MouseButtons, true, 1000, false}, {Mode::MouseDrag, true, 1002, false},
      {Mode::MouseMotion, true, 1003, false}, {Mode::FocusEvents, true, 1004, false},
      {Mode::MouseUtf8, true, 1005, false}, {Mode::MouseSgr, true, 1006, false},
      {Mode::AlternateScroll, true, 1007, false}, {Mode::MouseUrxvt, true, 1015, false},
      {Mode::AltScreen, true, 1049, false}, {Mode::BracketedPaste, true, 2004, false},
      {Mode::SynchronizedOutput, true, 2026, false},
      {Mode::MouseSgrPixels, true, 1016, false}, {Mode::MouseDetailed, true, 5523, false},
      {Mode::ColorSchemeReports, true, 2031, false}, {Mode::VisibilityReports, true, 2033, false},
      {Mode::InBandResize, true, 2048, false}, {Mode::BidiAutodetect, true, 2501, false},
      {Mode::SixelPrivateColors, true, 1070, true}, {Mode::SixelCursorRight, true, 8452, false},
      {Mode::PasteEvents, true, 5522, false}, {Mode::TermiosSignals, true, 19997, false},
    }

    # :nodoc:
    # The modes that are reported but cannot change (DECRQM 3 and 4).
    FIXED_MODES = {Mode::HalfDuplex, Mode::ModemControl, Mode::TransmitRateLimit, Mode::KeyPosition,
                   Mode::Overscan, Mode::CrtSaver, Mode::SecondaryKeyboard, Mode::KeyboardUsage}

    # :nodoc:
    # The state of every `Mode`.
    class Modes
      @on = StaticArray(Bool, 128).new(false)

      private ANSI    = MODES.select { |m| !m[1] }.to_h { |m| {m[2], m[0]} }
      private PRIVATE = MODES.select(&.[1]).to_h { |m| {m[2], m[0]} }

      def initialize
        reset
      end

      # Puts every mode back to its power-on value.
      def reset : Nil
        MODES.each { |(mode, _, _, on)| @on[mode.value] = on }
      end

      @[AlwaysInline]
      def [](mode : Mode) : Bool
        @on.unsafe_fetch(mode.value)
      end

      def []=(mode : Mode, on : Bool) : Bool
        @on[mode.value] = on
      end

      # The mode numbered *n* (DEC private with *dec*), nil when unknown.
      def self.find(n : Int32, dec : Bool) : Mode?
        dec ? PRIVATE[n]? : ANSI[n]?
      end
    end
  end
end
