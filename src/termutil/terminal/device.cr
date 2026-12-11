class TermUtil::Terminal
  # The keyboard LEDs a program lights (DECLL, numbered as xterm does).
  @[Flags]
  enum Leds : UInt8
    NumLock
    CapsLock
    ScrollLock
  end

  # The volume of a bell (DECSWBV, DECSMBV).
  enum BellVolume
    Off
    Low
    High
  end

  # Returns the keyboard LEDs the program lit (DECLL).
  getter leds = Leds::None

  # Returns the warning bell's volume (DECSWBV). BEL sends `Event::Bell`
  # whatever it is.
  getter bell_volume = BellVolume::High

  # Returns the margin bell's volume (DECSMBV).
  getter margin_bell_volume = BellVolume::High

  # The volume of each DECSWBV and DECSMBV parameter, 0 to 8.
  private WARNING_VOLUMES = {BellVolume::Off, BellVolume::Off, BellVolume::Low, BellVolume::Low, BellVolume::Low,
                             BellVolume::High, BellVolume::High, BellVolume::High, BellVolume::High}
  private MARGIN_VOLUMES = {BellVolume::High, BellVolume::Off, BellVolume::Low, BellVolume::Low, BellVolume::Low,
                            BellVolume::High, BellVolume::High, BellVolume::High, BellVolume::High}

  # DECLL: 0 puts every LED out, 1-3 light one, 21-23 put one out.
  private def decll(p : VT::Params) : Nil
    return set_leds(Leds::None) if p.empty?
    leds = @leds
    p.each do |n|
      case n
      when 0      then leds = Leds::None
      when 1..3   then leds |= Leds.new(1_u8 << (n - 1))
      when 21..23 then leds &= ~Leds.new(1_u8 << (n - 21))
      end
    end
    set_leds(leds)
  end

  private def set_leds(leds : Leds) : Nil
    return if leds == @leds
    @leds = leds
    @events << Event::LedsChanged.new(leds)
  end

  private def decswbv(p : VT::Params) : Nil
    WARNING_VOLUMES[p[0]]?.try { |v| @bell_volume = v }
  end

  private def decsmbv(p : VT::Params) : Nil
    MARGIN_VOLUMES[p[0]]?.try { |v| @margin_bell_volume = v }
  end

  private def reset_device : Nil
    set_leds(Leds::None)
    @bell_volume = @margin_bell_volume = BellVolume::High
  end
end
