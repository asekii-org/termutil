require "./spec_helper"

private alias MA = TermUtil::Terminal::MouseAction
private alias M = TermUtil::Terminal::Mode

describe "kitty extensions" do
  it "resets bold and faint apart (SGR 221, 222)" do
    t = term
    t.feed("\e[1;2ma\e[221mb\e[1;2m\e[222mc")
    t.cell(0, 0).attr.bold?.should be_true
    t.cell(1, 0).attr.bold?.should be_false
    t.cell(1, 0).attr.faint?.should be_true
    t.cell(2, 0).attr.bold?.should be_true
    t.cell(2, 0).attr.faint?.should be_false
  end

  it "saves and restores every private mode without parameters" do
    t = term
    t.feed("\e[?1004h\e[?2004h\e[?6h\e[?s")
    t.feed("\e[?1004l\e[?2004l\e[?25l\e[?6l")
    t.feed("\e[1;1H\e[?r")
    t.mode?(M::FocusEvents).should be_true
    t.mode?(M::BracketedPaste).should be_true
    t.mode?(M::CursorVisible).should be_true
    t.mode?(M::Origin).should be_false
  end

  it "saves and restores the private modes given" do
    t = term
    t.feed("\e[?1004h\e[?1004s\e[?1004l")
    t.mode?(M::FocusEvents).should be_false
    t.feed("\e[?1004r")
    t.mode?(M::FocusEvents).should be_true
  end

  it "moves the screen into the history (CSI 22 J)" do
    t = term(10, 4)
    t.feed("one\r\ntwo\r\nthree")
    t.feed("\e[22J")
    t.history_size.should eq 3
    lines(t).all?(&.empty?).should be_true
  end

  it "reports the pointer leaving in SGR pixel form (1016)" do
    t = term
    t.cell_pixels = {8, 16}
    t.feed("\e[?1003h\e[?1016h")
    t.mouse(MA::Press, 1, 2, 1, pixel: {20, 20})
    t.mouse(MA::Leave, 0, 0, 0, TermUtil::Mods::Shift)
    String.new(t.take_output).should eq "\e[<0;21;21M\e[<295;1;1M"
  end

  describe "detailed mouse reports (5523)" do
    it "reports enter, press, motion, release and leave" do
      t = term
      t.cell_pixels = {8, 16}
      t.feed("\e[?1002h\e[?5523h")
      t.mouse(MA::Press, 1, 2, 1, pixel: {20, 20})
      t.mouse(MA::Motion, 1, 2, 1, held: true, pixel: {21, 20})
      t.mouse(MA::Motion, 1, 2, 1, held: true, pixel: {21, 20}).should be_false
      t.mouse(MA::Leave, 0, 0, 0)
      t.mouse(MA::Release, 1, 2, 1, pixel: {21, 20})
      out = String.new(t.take_output)
      events = out.scan(/\e\[>(\d+):(\d+);([^M]*)M/).map { |m| {m[1].to_i, m[2].to_i, m[3].split(';')} }
      events.map(&.[0]).should eq [5, 1, 3, 2, 6]
      events.map(&.[1]).should eq [1, 2, 3, 4, 5]
      press = events[1][2]
      press[0..5].should eq ["3", "2", "20", "20", "1", "1"]
      press[7..].should eq ["1", "1"]
      events[2][2][5].should eq "1"
      release = events[3][2]
      release[4].should eq "0"
      release[7..].should eq ["1", "1"]
    end

    it "counts clicks" do
      t = term
      t.feed("\e[?1000h\e[?5523h")
      2.times do
        t.mouse(MA::Press, 1, 0, 0)
        t.mouse(MA::Release, 1, 0, 0)
      end
      out = String.new(t.take_output)
      out.scan(/\e\[>1:[^M]*;1;(\d+)M/).map(&.[1]).should eq ["1", "2"]
    end

    it "reports scrolling in pixels with negative values as sub-parameters" do
      t = term
      t.cell_pixels = {8, 16}
      t.feed("\e[?1000h\e[?5523h")
      t.mouse_scroll(0, 0, 0.0, -1.0, pixel: {0, 0})
      out = String.new(t.take_output)
      out.should match /\e\[>4:2;1;1;0;0;0;1;\d+:\d+;0;16:1;2;0;0;0M\z/
    end

    it "writes negative positions as sub-parameters" do
      t = term
      t.feed("\e[?1000h\e[?5523h")
      t.mouse(MA::Press, 1, 0, 0, pixel: {-3, 4})
      String.new(t.take_output).should contain ";1;1;3:1;4;"
    end

    it "is off for X10 tracking" do
      t = term
      t.feed("\e[?9h\e[?5523h")
      t.mouse(MA::Press, 1, 0, 0)
      String.new(t.take_output).should eq "\e[M !!"
    end
  end

  describe "XDG activation tokens (OSC 5524)" do
    it "answers support queries" do
      reply(term, "\e]5524;i=a1:p=?\e\\").should eq "\e]5524;i=a1:p=?;ok\e\\"
    end

    it "ignores bad ids" do
      reply(term, "\e]5524;i=a b\e\\").should eq ""
      reply(term, "\e]5524;x=1\e\\").should eq ""
    end

    it "refuses without focus or recent input" do
      t = term
      reply(t, "\e]5524;i=x\e\\").should eq "\e]5524;i=x:e=ENOTFOCUSED\e\\"
      t.focus(true)
      reply(t, "\e]5524;i=x\a").should eq "\e]5524;i=x:e=ENOINPUT\a"
    end

    it "asks the host and answers with the token" do
      t = term
      t.focus(true)
      t.pressed
      reply(t, "\e]5524;i=x\e\\").should eq ""
      ids = [] of String
      t.each_event { |e| ids << e.id if e.is_a?(TermUtil::Terminal::Event::ActivationRequest) }
      ids.should eq ["x"]
      t.activation_token("x", "tok")
      String.new(t.take_output).should eq "\e]5524;i=x;#{Base64.strict_encode("tok")}\e\\"
      t.activation_token("x", "tok")
      t.output?.should be_false
    end

    it "fails a second request with the same id while one waits" do
      t = term
      t.focus(true)
      t.pressed
      t.feed("\e]5524;i=x\e\\")
      reply(t, "\e]5524;i=x\e\\").should eq "\e]5524;i=x:e=EFAILED\e\\"
      t.activation_failed("x", TermUtil::Terminal::ActivationError::TimedOut)
      String.new(t.take_output).should eq "\e]5524;i=x:e=ETIMEDOUT\e\\"
    end

    it "refuses the token when the focus went" do
      t = term
      t.focus(true)
      t.pressed
      t.feed("\e]5524;i=x\e\\")
      t.focus(false)
      t.activation_token("x", "tok")
      String.new(t.take_output).should eq "\e]5524;i=x:e=ENOTFOCUSED\e\\"
    end
  end

  it "drops idle records at a prompt and keeps done ones until a key press" do
    t = term
    t.feed("\e]7501;state=idle\e\\\e]7501;id=b:state=done\e\\\e]133;A\a")
    t.program_statuses.map(&.id).should eq ["b"]
    t.key(TermUtil::KeyEvent.new(TermUtil::Key::Return))
    t.program_statuses.should be_empty
  end
end
