require "./spec_helper"

# The cursor's pen as DECRQSS reports it.
private def pen(t : TermUtil::Terminal) : String
  reply(t, "\eP$qm\e\\")
end

describe TermUtil::Terminal do
  describe "SGR stack (XTPUSHSGR, XTPOPSGR)" do
    it "restores the whole pen" do
      t = term
      t.feed("\e[1;31;4:3m\e[\#{\e[0;32m\e[#}")
      pen(t).should eq "\eP1$r0;1;4:3;31m\e\\"
    end

    it "takes the # p and # q aliases" do
      t = term
      t.feed("\e[3m\e[#p\e[0m\e[#q")
      pen(t).should eq "\eP1$r0;3m\e\\"
    end

    it "restores only the parts a push names" do
      t = term
      t.feed("\e[1;31;42m\e[1;30\#{\e[0;33;44m\e[#}")
      pen(t).should eq "\eP1$r0;1;31;44m\e\\"
    end

    it "nests and ignores pops of an empty stack" do
      t = term
      t.feed("\e[1m\e[\#{\e[3m\e[\#{\e[0m\e[#}")
      pen(t).should eq "\eP1$r0;1;3m\e\\"
      t.feed("\e[#}\e[#}")
      pen(t).should eq "\eP1$r0;1m\e\\"
    end

    it "keeps at most ten levels" do
      t = term
      11.times { |i| t.feed("\e[#{31 + i % 7}m\e[\#{") }
      t.feed("\e[0m")
      11.times { t.feed("\e[#}") }
      pen(t).should eq "\eP1$r0;31m\e\\"
    end

    it "empties on a soft reset" do
      t = term
      t.feed("\e[1m\e[\#{\e[!p\e[#}")
      pen(t).should eq "\eP1$r0m\e\\"
    end
  end

  describe "scroll speed (DECSSCLS)" do
    it "reports the speed set, and 0 after a reset" do
      t = term
      reply(t, "\eP$q p\e\\").should eq "\eP1$r0 p\e\\"
      t.feed("\e[9 p")
      reply(t, "\eP$q p\e\\").should eq "\eP1$r9 p\e\\"
      t.feed("\e[12 p")
      reply(t, "\eP$q p\e\\").should eq "\eP1$r9 p\e\\"
      t.feed("\ec")
      reply(t, "\eP$q p\e\\").should eq "\eP1$r0 p\e\\"
    end
  end

  describe "#reset" do
    it "resets hard as RIS does" do
      t = term
      t.feed("ab\e[4h\e[1m")
      t.reset
      lines(t)[0].should eq ""
      t.mode?(:insert).should be_false
      pen(t).should eq "\eP1$r0m\e\\"
    end

    it "resets soft as DECSTR does, keeping the screen" do
      t = term
      t.feed("ab\e[4h\e[1m")
      t.reset(hard: false)
      lines(t)[0].should eq "ab"
      t.mode?(:insert).should be_false
      pen(t).should eq "\eP1$r0m\e\\"
    end
  end

  it "counts history and screen rows (#line_count)" do
    t = term(10, 3)
    t.line_count.should eq 3
    t.feed("1\r\n2\r\n3\r\n4\r\n5")
    t.line_count.should eq 5
  end
end
