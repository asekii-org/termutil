require "./spec_helper"

describe TermUtil::Terminal do
  describe "device attributes" do
    it "identifies as a VT510" do
      t = term
      reply(t, "\e[c").should eq "\e[?65;1;4;6;9;15;17;21;22;28c"
      reply(t, "\e[>c").should eq "\e[>61;10;0c"
      reply(t, "\e[=c").should eq "\eP!|00000000\e\\"
      reply(t, "\eZ").should eq "\e[?65;1;4;6;9;15;17;21;22;28c"
    end

    it "follows the conformance level" do
      t = term
      reply(t, "\e[61\"p\e[c").should eq "\e[?1;2c"
      reply(t, "\e[63;1\"p\e[c").should eq "\e[?63;1;4;6;9;15;17;21;22;28c"
    end

    it "sends 8-bit controls after S8C1T" do
      t = term
      reply(t, "\e G\e[5n").to_slice.should eq Bytes[0x9b, '0'.ord, 'n'.ord]
      reply(t, "\e F\e[5n").should eq "\e[0n"
    end
  end

  describe "status reports" do
    it "reports the cursor position, relative in origin mode" do
      t = term(10, 6)
      reply(t, "\e[3;4H\e[6n").should eq "\e[3;4R"
      reply(t, "\e[2;5r\e[?6h\e[2;3H\e[6n").should eq "\e[2;3R"
      reply(t, "\e[?6n").should eq "\e[?2;3;1R"
    end

    it "answers the DEC status requests" do
      t = term
      reply(t, "\e[5n").should eq "\e[0n"
      reply(t, "\e[?15n").should eq "\e[?13n"
      reply(t, "\e[?25n").should eq "\e[?20n"
      reply(t, "\e[?26n").should eq "\e[?27;1;0;0n"
      reply(t, "\e[?55n").should eq "\e[?53n"
      reply(t, "\e[?62n").should eq "\e[0*{"
      reply(t, "\e[?63;7n").should eq "\eP7!~0000\e\\"
      reply(t, "\e[?75n").should eq "\e[?70n"
      reply(t, "\e[?85n").should eq "\e[?83n"
    end

    it "sends the answerback on ENQ" do
      t = term(answerback: "hi")
      reply(t, "\x05").should eq "hi"
    end
  end

  describe "mode reports" do
    it "reports set, reset, fixed and unknown modes" do
      t = term
      reply(t, "\e[?7$p").should eq "\e[?7;1$y"
      reply(t, "\e[?7l\e[?7$p").should eq "\e[?7;2$y"
      reply(t, "\e[4$p").should eq "\e[4;2$y"
      reply(t, "\e[?103$p").should eq "\e[?103;4$y"
      reply(t, "\e[?1049h\e[?1049$p").should eq "\e[?1049;1$y"
      reply(t, "\e[?9999$p").should eq "\e[?9999;0$y"
    end
  end

  describe "DECRQSS" do
    it "reports settings" do
      t = term(10, 5)
      reply(t, "\e[1;4;38;5;100m\eP$qm\e\\").should eq "\eP1$r0;1;4;38:5:100m\e\\"
      reply(t, "\e[2;4r\eP$qr\e\\").should eq "\eP1$r2;4r\e\\"
      reply(t, "\e[4 q\eP$q q\e\\").should eq "\eP1$r4 q\e\\"
      reply(t, "\eP$q\"p\e\\").should eq "\eP1$r65;1\"p\e\\"
      reply(t, "\e[1\"q\eP$q\"q\e\\").should eq "\eP1$r1\"q\e\\"
      reply(t, "\eP$q$|\e\\").should eq "\eP1$r10$|\e\\"
      reply(t, "\eP$qx\e\\").should eq "\eP0$r\e\\"
    end
  end

  describe "presentation state" do
    it "reports and restores the cursor information" do
      t = term(10, 5)
      report = reply(t, "\e[3;4H\e[1;7m\e)0\e[1$w")
      report.should eq "\eP1$u3;4;1;I;@;@;0;2;@;B0%5%5\e\\"
      t.feed("\e[H\e[0m\e)B")
      t.feed(report.sub("$u", "$t"))
      t.cursor.should eq({3, 2})
      t.feed("x")
      t.cell(3, 2).attr.bold?.should be_true
      t.cell(3, 2).attr.reverse?.should be_true
    end

    it "reports and restores the tab stops" do
      t = term(20, 1)
      reply(t, "\e[2$w").should eq "\eP2$u9/17\e\\"
      t.feed("\eP2$t3/5\e\\\r\t")
      t.cursor.should eq({2, 0})
    end
  end

  describe "other reports" do
    it "checksums a rectangle" do
      t = term(5, 2)
      reply(t, "AB\e[1;1;1;1;1;2*y").should eq "\eP1!~FF7D\e\\"
    end

    it "reports the displayed extent" do
      t = term(10, 5)
      reply(t, "\e[\"v").should eq "\e[5;10;1;1;1\"w"
    end

    it "reports and sets the user-preferred supplemental set" do
      t = term
      reply(t, "\e[&u").should eq "\eP0!u%5\e\\"
      reply(t, "\eP1!uA\e\\\e[&u").should eq "\eP1!uA\e\\"
    end

    it "reports the text area size" do
      t = term(10, 5)
      reply(t, "\e[18t").should eq "\e[8;5;10t"
    end
  end

  describe "events" do
    it "reports titles, the bell and size requests" do
      t = term
      t.feed("\e]2;hello\a\a\e[?3h\e]1;icon\e\\")
      events = [] of TermUtil::Terminal::AnyEvent
      t.each_event { |e| events << e }
      events.should eq [TermUtil::Terminal::Event::Title.new("hello"), TermUtil::Terminal::Event::Bell.new,
                        TermUtil::Terminal::Event::Resize.new(132, nil),
                        TermUtil::Terminal::Event::IconTitle.new("icon")]
      t.title.should eq "hello"
    end

    it "pushes and pops titles" do
      t = term
      t.feed("\e]2;a\a\e[22t\e]2;b\a\e[23t")
      t.title.should eq "a"
    end
  end
end
