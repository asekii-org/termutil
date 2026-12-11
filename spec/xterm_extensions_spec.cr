require "./spec_helper"

private alias T = TermUtil::Terminal
private alias Ev = TermUtil::Terminal::Event

private def events(t) : Array(T::AnyEvent)
  list = [] of T::AnyEvent
  t.each_event { |e| list << e }
  list
end

private def b64(s : String) : String
  Base64.strict_encode(s)
end

describe "XTWINOPS" do
  it "asks the host to act on the window" do
    t = term
    t.feed("\e[2t\e[1t\e[5t\e[6t\e[7t\e[9;1t\e[9;0t\e[10;2t\e[3;40;50t")
    events(t).should eq [Ev::WindowOp.new(T::WindowAction::Iconify), Ev::WindowOp.new(T::WindowAction::Deiconify),
                         Ev::WindowOp.new(T::WindowAction::Raise), Ev::WindowOp.new(T::WindowAction::Lower),
                         Ev::WindowOp.new(T::WindowAction::Refresh), Ev::WindowOp.new(T::WindowAction::Maximize),
                         Ev::WindowOp.new(T::WindowAction::Restore),
                         Ev::WindowOp.new(T::WindowAction::FullscreenToggle), Ev::WindowMove.new(40, 50)]
  end

  it "asks for sizes in cells and pixels" do
    t = term
    t.cell_pixels = {8, 16}
    t.feed("\e[8;12;30t\e[8;;30t\e[4;160;80t")
    events(t).should eq [Ev::Resize.new(30, 12), Ev::Resize.new(30, nil), Ev::Resize.new(10, 10)]
  end

  it "takes 0 as the screen's size when the host knows it" do
    t = term
    t.feed("\e[8;0;0t")
    events(t).should be_empty
    t.screen_pixels = {800, 480}
    t.feed("\e[8;0;0t")
    events(t).should eq [Ev::Resize.new(100, 30)]
  end

  it "reports the window state, position and screen size" do
    t = term
    reply(t, "\e[11t").should eq "\e[1t"
    t.iconified = true
    reply(t, "\e[11t").should eq "\e[2t"
    t.window_position = {12, 34}
    reply(t, "\e[13t").should eq "\e[3;12;34t"
    reply(t, "\e[15t").should eq "\e[5;80;80t"
    reply(t, "\e[19t").should eq "\e[9;5;10t"
    t.screen_pixels = {1920, 1080}
    reply(t, "\e[15t").should eq "\e[5;1080;1920t"
    reply(t, "\e[19t").should eq "\e[9;67;240t"
  end

  it "reports titles only when the options allow" do
    t = term
    t.feed("\e]0;hi\e\\")
    reply(t, "\e[21t\e[20t").should eq ""
    t = term(report_titles: true)
    t.feed("\e]2;hi\e\\\e]1;ic\e\\")
    reply(t, "\e[21t\e[20t").should eq "\e]lhi\e\\\e]Lic\e\\"
  end

  it "saves and restores the title, the icon title or both" do
    t = term
    t.feed("\e]2;a\e\\\e]1;b\e\\\e[22;2t\e]0;c\e\\\e[23;0t")
    {t.title, t.icon_title}.should eq({"a", "c"})
    t.feed("\e[22;0t\e]0;d\e\\\e[23;1t")
    {t.title, t.icon_title}.should eq({"d", "c"})
  end
end

describe "XTSMTITLE and XTRMTITLE" do
  it "sets and reports titles in hex" do
    t = term(report_titles: true)
    t.feed("\e[>0;1t\e]2;6869\e\\")
    t.title.should eq "hi"
    reply(t, "\e[21t").should eq "\e]l6869\e\\"
    t.feed("\e]2;zz\e\\")
    t.title.should eq "hi"
    t.feed("\e[>T\e]2;6869\e\\")
    t.title.should eq "6869"
  end

  it "reports titles in Latin-1 without the UTF-8 mode" do
    t = term(report_titles: true)
    t.feed("\e]2;é€\e\\\e[>3T")
    reply(t, "\e[21t").to_slice.should eq Bytes[0x1b, 0x5d, 0x6c, 0xe9, 0x3f, 0x1b, 0x5c]
  end
end

describe "XTCHECKSUM" do
  it "changes how DECRQCRA sums" do
    t = term
    t.feed("\e[1mA")
    reply(t, "\e[1;1;1;1;1;1*y").should eq "\eP1!~FF3F\e\\"
    t.feed("\e[1#y")
    reply(t, "\e[1;1;1;1;1;1*y").should eq "\eP1!~00C1\e\\"
    t.feed("\e[3#y")
    reply(t, "\e[1;1;1;1;1;1*y").should eq "\eP1!~0041\e\\"
  end

  it "counts low bytes unless asked for whole code points" do
    t = term
    t.feed("\u0141e\u0301\e[1#y")
    reply(t, "\e[1;1;1;1;1;2*y").should eq "\eP1!~00A6\e\\"
    t.feed("\e[17#y")
    reply(t, "\e[1;1;1;1;1;2*y").should eq "\eP1!~04A7\e\\"
  end
end

describe "XTREPORTSGR" do
  it "reports what every cell of the rectangle shares" do
    t = term
    t.feed("\e[1;3;31mab\e[22mc")
    reply(t, "\e[1;1;1;2#|").should eq "\e[0;1;3;31m"
    reply(t, "\e[1;1;1;3#|").should eq "\e[0;3;31m"
    reply(t, "\e[2;1;2;3#|").should eq "\e[0m"
  end
end

describe "XTSHIFTESCAPE" do
  it "says whether the program gets Shift with the mouse" do
    t = term
    t.shift_to_program?.should be_false
    t.feed("\e[>1s")
    t.shift_to_program?.should be_true
    t.feed("\e[>2s")
    t.shift_to_program?.should be_true
    t.feed("\e[>s")
    t.shift_to_program?.should be_false
  end
end

describe "DECLL, DECSWBV and DECSMBV" do
  it "lights and puts out LEDs" do
    t = term
    t.feed("\e[1;3q")
    t.leds.should eq T::Leds::NumLock | T::Leds::ScrollLock
    t.feed("\e[21q\e[2q")
    t.leds.should eq T::Leds::CapsLock | T::Leds::ScrollLock
    t.feed("\e[q")
    events(t).should eq [Ev::LedsChanged.new(T::Leds::NumLock | T::Leds::ScrollLock),
                         Ev::LedsChanged.new(T::Leds::ScrollLock),
                         Ev::LedsChanged.new(T::Leds::CapsLock | T::Leds::ScrollLock),
                         Ev::LedsChanged.new(T::Leds::None)]
  end

  it "sets the bell volumes" do
    t = term
    t.feed("\e[1 t\e[3 u")
    {t.bell_volume, t.margin_bell_volume}.should eq({T::BellVolume::Off, T::BellVolume::Low})
    t.feed("\e[0 u\e[8 t")
    {t.bell_volume, t.margin_bell_volume}.should eq({T::BellVolume::High, T::BellVolume::High})
    t.feed("\e[1 t\ec")
    t.bell_volume.should eq T::BellVolume::High
  end
end

describe "OSC 1337" do
  it "sets the working directory, the cursor shape and marks" do
    t = term
    t.feed("\e]1337;CurrentDir=/tmp/a b\a")
    events(t).should eq [Ev::WorkingDirectory.new("file://#{System.hostname}/tmp/a%20b", System.hostname.presence, "/tmp/a b")]
    t.feed("\e]1337;CursorShape=1\a")
    t.cursor_style.should eq 5
    t.feed("\e[2 q\e]1337;CursorShape=2\a")
    t.cursor_style.should eq 4
    t.feed("\e]1337;SetMark\a\n\n\n\n\n\n")
    t.scroll_to_mark(-1).should be_true
    t.capture(:vt).should contain "\e]1337;SetMark\e\\"
  end

  it "clears the history" do
    t = term(10, 2)
    t.feed("a\r\nb\r\nc\e]1337;ClearScrollback\a")
    expect_raises(IndexError) { t.row_text(-1) }
  end

  it "copies text between CopyToClipboard and EndCopy" do
    t = term
    t.feed("\e]1337;CopyToClipboard=\ahi\r\nthere\e]1337;EndCopy\ax")
    events(t).should eq [Ev::Clipboard.new("c", "hi\r\nthere")]
    t.row_text(0).should eq "x"
    t.feed("\e]1337;CopyToClipboard=find\aq\e]1337;EndCopy\a")
    events(t).should be_empty
  end

  it "asks for attention and focus, sets the badge" do
    t = term
    t.feed("\e]1337;RequestAttention=yes\a\e]1337;StealFocus\a\e]1337;SetBadgeFormat=#{b64("\\(user.x)")}\a")
    events(t).should eq [Ev::Attention.new(T::AttentionRequest::Start), Ev::WindowOp.new(T::WindowAction::Focus),
                         Ev::Badge.new("\\(user.x)")]
    t.badge.should eq "\\(user.x)"
  end

  it "reports variables" do
    t = term
    t.feed("\e]1337;SetUserVar=x=#{b64("v")}\a")
    reply(t, "\e]1337;ReportVariable=#{b64("user.x")}\a").should eq "\e]1337;ReportVariable=#{b64("v")}\a"
    reply(t, "\e]1337;ReportVariable=#{b64("session.columns")}\e\\").should eq "\e]1337;ReportVariable=#{b64("10")}\e\\"
    reply(t, "\e]1337;ReportVariable=#{b64("nope")}\e\\").should eq "\e]1337;ReportVariable=\e\\"
  end
end

describe "sixel modes" do
  it "leaves the cursor right of the image with 8452" do
    t = term
    t.feed("\ePq#1;2;100;0;0#1~~\e\\")
    t.cursor.should eq({0, 1})
    t = term
    t.feed("\e[?8452h\ePq#1;2;100;0;0#1~~\e\\")
    t.cursor.should eq({1, 0})
  end

  it "shares color registers between images with 1070 reset" do
    t = term
    t.feed("\e[?1070l\ePq#1;2;100;0;0#1~\e\\\ePq#1~\e\\")
    t.placements.last.image.pixels[0, 4].should eq Bytes[0xff, 0, 0, 0xff]
    t = term
    t.feed("\ePq#1;2;100;0;0#1~\e\\\ePq#1~\e\\")
    t.placements.last.image.pixels[0, 4].should_not eq Bytes[0xff, 0, 0, 0xff]
  end
end
