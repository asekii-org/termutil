require "./spec_helper"

private def glyph_term : TermUtil::Terminal
  t = term
  t.glyph_protocol = true
  t
end

private def ask(t : TermUtil::Terminal, body : String) : String
  t.feed("\e_25a1;#{body}\e\\")
  String.new(t.take_output)
end

private SQUARE = "fill=nonzero,fg:M0 0H10V10H0z"

describe "glyph protocol" do
  it "ignores requests unless enabled" do
    t = term
    ask(t, "s").should eq ""
    ask(t, "r;cp=100000;fmt=vg;vb=0,0,10,10;#{SQUARE}").should eq ""
    t.glyphs.should be_empty
  end

  it "lists vg as its only format" do
    ask(glyph_term, "s").should eq "\e_25a1;s;fmt=vg\e\\"
  end

  it "registers and clears vector glyphs" do
    t = glyph_term
    g0 = t.glyphs_generation
    ask(t, "r;cp=100000;fmt=vg;vb=0,0,10,10;width=2;#{SQUARE}").should eq "\e_25a1;r;cp=100000;status=0\e\\"
    t.glyphs[0x100000].width.should eq 2
    t.glyphs_generation.should_not eq g0
    ask(t, "q;cp=100000").should eq "\e_25a1;q;cp=100000;status=glossary\e\\"
    ask(t, "q;cp=41").should eq "\e_25a1;q;cp=41;status=\e\\"
    ask(t, "c;cp=100000").should eq "\e_25a1;c;cp=100000;status=0\e\\"
    t.glyphs.should be_empty
    ask(t, "c;cp=100001").should eq "\e_25a1;c;cp=100001;status=0\e\\"
    ask(t, "r;cp=1003ff;fmt=vg;vb=0,0,10,10;#{SQUARE}")
    ask(t, "c").should eq "\e_25a1;c;status=0\e\\"
    t.glyphs.should be_empty
  end

  it "reports the first problem" do
    t = glyph_term
    ask(t, "r;cp=e000;fmt=xx;vb=0,0,10,10;#{SQUARE}").should eq "\e_25a1;r;cp=e000;status=1;reason=out_of_namespace\e\\"
    ask(t, "r;cp=100000;vb=0,0,10,10;#{SQUARE}").should eq "\e_25a1;r;cp=100000;status=1;reason=unsupported_format\e\\"
    ask(t, "r;cp=100000;fmt=glyf;AAAA").should eq "\e_25a1;r;cp=100000;status=1;reason=unsupported_format\e\\"
    ask(t, "r;cp=100000;fmt=vg;vb=0,0,10,10;width=3;x").should eq "\e_25a1;r;cp=100000;status=1;reason=malformed_payload\e\\"
    ask(t, "r;cp=100000;fmt=vg;vb=0,0,10,10;fill=bogus").should eq "\e_25a1;r;cp=100000;status=1;reason=malformed_payload\e\\"
    ask(t, "c;cp=41").should eq "\e_25a1;c;cp=41;status=1;reason=out_of_namespace\e\\"
    t.glyphs.should be_empty
  end

  it "replies by level" do
    t = glyph_term
    ask(t, "r;cp=100000;fmt=vg;vb=0,0,10,10;reply=0;#{SQUARE}").should eq ""
    ask(t, "r;cp=100000;fmt=vg;vb=0,0,10,10;reply=2;#{SQUARE}").should eq ""
    ask(t, "r;cp=41;fmt=vg;reply=2;x").should eq "\e_25a1;r;cp=41;status=1;reason=out_of_namespace\e\\"
    ask(t, "r;cp=41;fmt=vg;reply=0;x").should eq ""
    ask(t, "c;reply=2").should eq ""
    ask(t, "r;cp=100000;fmt=vg;vb=0,0,10,10;reply=9;#{SQUARE}").should eq "\e_25a1;r;cp=100000;status=0\e\\"
  end

  it "answers malformed and grapheme queries" do
    t = glyph_term
    ask(t, "q").should eq "\e_25a1;q;reason=malformed_query\e\\"
    ask(t, "q;cp=d800").should eq "\e_25a1;q;reason=malformed_query\e\\"
    ask(t, "q;cp=zz").should eq "\e_25a1;q;reason=malformed_query\e\\"
    ask(t, "q;grapheme=1F468,200D").should eq "\e_25a1;q;grapheme=1f468,200d;reason=unsupported\e\\"
  end

  it "clears the glossary on RIS" do
    t = glyph_term
    ask(t, "r;cp=100000;fmt=vg;vb=0,0,10,10;#{SQUARE}")
    t.feed("\ec")
    t.glyphs.should be_empty
  end
end
