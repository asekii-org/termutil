require "./params"

# :nodoc:
module TermUtil::VT
  # :nodoc:
  # The DEC ANSI parser (Paul Williams' state machine) with UTF-8 text.
  #
  # `#feed` calls the handler, any object with these methods:
  #
  # - `print(rune : UInt32)` and `print_ascii(bytes : Bytes)`: text; a run
  #   of printable ASCII arrives whole
  # - `execute(byte : UInt8)`: a C0 control
  # - `esc_dispatch(inter : UInt32, final : UInt8)`
  # - `csi_dispatch(params : Params, prefix : UInt8, inter : UInt32, final : UInt8)`
  # - `osc_dispatch(data : Bytes, bell : Bool)`: *bell* when BEL ended it
  # - `dcs_hook(params : Params, prefix : UInt8, inter : UInt32, final : UInt8)`,
  #   `dcs_put(byte : UInt8)`, `dcs_unhook`
  # - `apc_dispatch(data : Bytes)`: an APC string (SOS and PM are dropped)
  #
  # *prefix* is the private marker (`?`, `>`, `=`, `<`) or 0; *inter* the
  # intermediates, one byte each from the low end (`'$'.ord` for one,
  # `'!'.ord << 8 | '"'.ord` for two), or `INVALID` for more than two.
  # Control sequences arriving in pieces continue across calls.
  class Parser
    INVALID = 0xffff_ffff_u32
    # The most bytes an OSC string keeps; the rest is dropped.
    OSC_LIMIT = 1 << 20
    # The most bytes an inline image (OSC `1337;File=`) keeps.
    FILE_LIMIT = 1 << 26
    # How an inline image's OSC string starts.
    private FILE_PREFIX = "1337;File=".to_slice
    # The most bytes an APC string keeps (kitty graphics send chunks).
    APC_LIMIT = 1 << 24

    enum State : UInt8
      Ground
      Escape
      EscapeIntermediate
      CsiEntry
      CsiParam
      CsiIntermediate
      CsiIgnore
      DcsEntry
      DcsParam
      DcsIntermediate
      DcsPassthrough
      DcsIgnore
      OscString
      SosPmApcString
      ApcString
    end

    private enum Action : UInt8
      None
      Execute
      Collect
      Prefix
      Param
      EscDispatch
      CsiDispatch
      Put
      OscPut
      ApcPut
      Ignore
    end

    private STATES = State.values.size

    # Entry: action and next state per state and byte, `Action << 4 | State`.
    private TABLE = begin
      t = StaticArray(UInt8, 3840).new(0_u8)
      set = ->(s : State, r : Range(Int32, Int32), a : Action, n : State) do
        r.each { |b| t[s.value.to_i * 256 + b] = (a.value << 4) | n.value }
      end
      stay = ->(s : State, r : Range(Int32, Int32), a : Action) { set.call(s, r, a, s) }
      State.each do |s|
        stay.call(s, 0x80..0xff, Action::Ignore)
        stay.call(s, 0x00..0x17, Action::Execute)
        stay.call(s, 0x19..0x19, Action::Execute)
        stay.call(s, 0x1c..0x1f, Action::Execute)
        set.call(s, 0x18..0x18, Action::Execute, State::Ground)
        set.call(s, 0x1a..0x1a, Action::Execute, State::Ground)
        set.call(s, 0x1b..0x1b, Action::None, State::Escape)
      end
      stay.call(State::Ground, 0x20..0x7f, Action::None)

      e = State::Escape
      set.call(e, 0x20..0x2f, Action::Collect, State::EscapeIntermediate)
      set.call(e, 0x30..0x4f, Action::EscDispatch, State::Ground)
      set.call(e, 0x51..0x57, Action::EscDispatch, State::Ground)
      set.call(e, 0x59..0x5a, Action::EscDispatch, State::Ground)
      set.call(e, 0x5c..0x5c, Action::EscDispatch, State::Ground)
      set.call(e, 0x60..0x7e, Action::EscDispatch, State::Ground)
      set.call(e, 0x50..0x50, Action::None, State::DcsEntry)
      set.call(e, 0x5b..0x5b, Action::None, State::CsiEntry)
      set.call(e, 0x5d..0x5d, Action::None, State::OscString)
      set.call(e, 0x58..0x58, Action::None, State::SosPmApcString)
      set.call(e, 0x5e..0x5e, Action::None, State::SosPmApcString)
      set.call(e, 0x5f..0x5f, Action::None, State::ApcString)
      stay.call(e, 0x7f..0x7f, Action::Ignore)

      ei = State::EscapeIntermediate
      stay.call(ei, 0x20..0x2f, Action::Collect)
      set.call(ei, 0x30..0x7e, Action::EscDispatch, State::Ground)
      stay.call(ei, 0x7f..0x7f, Action::Ignore)

      ce = State::CsiEntry
      set.call(ce, 0x20..0x2f, Action::Collect, State::CsiIntermediate)
      set.call(ce, 0x30..0x39, Action::Param, State::CsiParam)
      set.call(ce, 0x3a..0x3b, Action::Param, State::CsiParam)
      set.call(ce, 0x3c..0x3f, Action::Prefix, State::CsiParam)
      set.call(ce, 0x40..0x7e, Action::CsiDispatch, State::Ground)
      stay.call(ce, 0x7f..0x7f, Action::Ignore)

      cp = State::CsiParam
      stay.call(cp, 0x30..0x3b, Action::Param)
      set.call(cp, 0x3c..0x3f, Action::None, State::CsiIgnore)
      set.call(cp, 0x20..0x2f, Action::Collect, State::CsiIntermediate)
      set.call(cp, 0x40..0x7e, Action::CsiDispatch, State::Ground)
      stay.call(cp, 0x7f..0x7f, Action::Ignore)

      ci = State::CsiIntermediate
      stay.call(ci, 0x20..0x2f, Action::Collect)
      set.call(ci, 0x30..0x3f, Action::None, State::CsiIgnore)
      set.call(ci, 0x40..0x7e, Action::CsiDispatch, State::Ground)
      stay.call(ci, 0x7f..0x7f, Action::Ignore)

      cg = State::CsiIgnore
      stay.call(cg, 0x20..0x3f, Action::Ignore)
      set.call(cg, 0x40..0x7e, Action::None, State::Ground)
      stay.call(cg, 0x7f..0x7f, Action::Ignore)

      de = State::DcsEntry
      {de, State::DcsParam, State::DcsIntermediate, State::DcsIgnore}.each do |s|
        stay.call(s, 0x00..0x17, Action::Ignore)
        stay.call(s, 0x19..0x19, Action::Ignore)
        stay.call(s, 0x1c..0x1f, Action::Ignore)
        stay.call(s, 0x7f..0x7f, Action::Ignore)
      end
      set.call(de, 0x20..0x2f, Action::Collect, State::DcsIntermediate)
      set.call(de, 0x30..0x3b, Action::Param, State::DcsParam)
      set.call(de, 0x3c..0x3f, Action::Prefix, State::DcsParam)
      set.call(de, 0x40..0x7e, Action::None, State::DcsPassthrough)

      dp = State::DcsParam
      stay.call(dp, 0x30..0x3b, Action::Param)
      set.call(dp, 0x3c..0x3f, Action::None, State::DcsIgnore)
      set.call(dp, 0x20..0x2f, Action::Collect, State::DcsIntermediate)
      set.call(dp, 0x40..0x7e, Action::None, State::DcsPassthrough)

      di = State::DcsIntermediate
      stay.call(di, 0x20..0x2f, Action::Collect)
      set.call(di, 0x30..0x3f, Action::None, State::DcsIgnore)
      set.call(di, 0x40..0x7e, Action::None, State::DcsPassthrough)

      stay.call(State::DcsIgnore, 0x20..0xff, Action::Ignore)

      pt = State::DcsPassthrough
      stay.call(pt, 0x00..0x17, Action::Put)
      stay.call(pt, 0x19..0x19, Action::Put)
      stay.call(pt, 0x1c..0x1f, Action::Put)
      stay.call(pt, 0x20..0xff, Action::Put)
      stay.call(pt, 0x7f..0x7f, Action::Ignore)

      os = State::OscString
      stay.call(os, 0x00..0x17, Action::Ignore)
      stay.call(os, 0x19..0x19, Action::Ignore)
      stay.call(os, 0x1c..0x1f, Action::Ignore)
      set.call(os, 0x07..0x07, Action::None, State::Ground)
      stay.call(os, 0x20..0xff, Action::OscPut)

      sp = State::SosPmApcString
      stay.call(sp, 0x00..0x17, Action::Ignore)
      stay.call(sp, 0x19..0x19, Action::Ignore)
      stay.call(sp, 0x1c..0x1f, Action::Ignore)
      stay.call(sp, 0x20..0xff, Action::Ignore)

      ap = State::ApcString
      stay.call(ap, 0x00..0x17, Action::Ignore)
      stay.call(ap, 0x19..0x19, Action::Ignore)
      stay.call(ap, 0x1c..0x1f, Action::Ignore)
      stay.call(ap, 0x20..0xff, Action::ApcPut)
      t
    end

    getter state = State::Ground
    @params = Params.new
    @prefix = 0_u8
    @inter = 0_u32
    @final = 0_u8
    @osc = IO::Memory.new
    @apc = IO::Memory.new
    # UTF-8 decoding: code point so far, bytes still needed, smallest valid value.
    @rune = 0_u32
    @need = 0
    @min = 0_u32

    # Returns to the ground state, dropping a sequence under way.
    def reset : Nil
      @state = State::Ground
      @need = 0
      @osc.clear
    end

    # Parses *data*, calling *handler* for each control function and text.
    def feed(data : Bytes, handler) : Nil
      i = 0
      n = data.size
      while i < n
        if @state.ground? && @need == 0
          start = i
          while i < n && 0x20 <= data.unsafe_fetch(i) <= 0x7e
            i += 1
          end
          handler.print_ascii(data[start, i - start]) if i > start
          break if i >= n
        end
        b = data.unsafe_fetch(i)
        i += 1
        if @state.ground? && (b >= 0x80 || @need > 0)
          if b >= 0x80
            utf8(b, handler)
            next
          end
          # Any other byte ends an unfinished UTF-8 sequence and is read again.
          @need = 0
          handler.print(0xfffd_u32)
          i -= 1
          next
        end
        step(b, handler)
      end
    end

    private def utf8(b : UInt8, handler) : Nil
      if @need > 0
        if b & 0xc0 == 0x80
          @rune = (@rune << 6) | (b & 0x3f)
          @need -= 1
          if @need == 0
            r = @rune
            r = 0xfffd_u32 if r < @min || r > 0x10ffff || 0xd800 <= r <= 0xdfff
            handler.print(r)
          end
          return
        end
        @need = 0
        handler.print(0xfffd_u32)
      end
      case b
      when 0xc2..0xdf
        @rune = (b & 0x1f).to_u32
        @need = 1
        @min = 0x80_u32
      when 0xe0..0xef
        @rune = (b & 0x0f).to_u32
        @need = 2
        @min = 0x800_u32
      when 0xf0..0xf4
        @rune = (b & 0x07).to_u32
        @need = 3
        @min = 0x10000_u32
      else
        handler.print(0xfffd_u32)
      end
    end

    private def step(b : UInt8, handler) : Nil
      entry = TABLE.unsafe_fetch(@state.value.to_i * 256 + b)
      action = Action.new(entry >> 4)
      nxt = State.new(entry & 0x0f)
      if nxt != @state || b == 0x1b
        leave(b, handler)
      end
      case action
      when .execute?      then handler.execute(b)
      when .collect?      then collect(b)
      when .prefix?       then @prefix = b
      when .param?        then param(b)
      when .esc_dispatch? then handler.esc_dispatch(@inter, b)
      when .csi_dispatch? then handler.csi_dispatch(@params, @prefix, @inter, b)
      when .put?          then handler.dcs_put(b)
      when .osc_put?      then @osc.write_byte(b) if @osc.size < OSC_LIMIT || file_osc?
      when .apc_put?      then @apc.write_byte(b) if @apc.size < APC_LIMIT
      end
      if nxt != @state || b == 0x1b
        @state = nxt
        enter(b, handler)
      end
    end

    # Whether the OSC string is an inline image still under `FILE_LIMIT`.
    private def file_osc? : Bool
      @osc.size < FILE_LIMIT && @osc.to_slice[0, FILE_PREFIX.size] == FILE_PREFIX
    end

    private def collect(b : UInt8) : Nil
      return if @inter == INVALID
      @inter = @inter > 0xff ? INVALID : (@inter << 8) | b
    end

    private def param(b : UInt8) : Nil
      case b
      when 0x3a then @params.separator(true)
      when 0x3b then @params.separator(false)
      else           @params.digit(b - 0x30)
      end
    end

    private def leave(b : UInt8, handler) : Nil
      case @state
      when .osc_string?
        # CAN and SUB cancel the string.
        handler.osc_dispatch(@osc.to_slice, b == 0x07) if b == 0x07 || b == 0x1b
        @osc.clear
      when .dcs_passthrough?
        handler.dcs_unhook
      when .apc_string?
        handler.apc_dispatch(@apc.to_slice) if b == 0x1b
        @apc.clear
      end
    end

    private def enter(b : UInt8, handler) : Nil
      case @state
      when .escape?, .csi_entry?, .dcs_entry?
        @params.clear
        @prefix = 0_u8
        @inter = 0_u32
      when .osc_string?
        @osc.clear
      when .apc_string?
        @apc.clear
      when .dcs_passthrough?
        handler.dcs_hook(@params, @prefix, @inter, b)
      end
    end
  end
end
