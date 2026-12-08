require "./spec_helper"

private def key(t, k : TermUtil::Key? = nil, code = 0, mods = TermUtil::Mods::None, text = "",
                action = TermUtil::KeyAction::Press) : String
  t.take_output
  t.key(TermUtil::KeyEvent.new(k, code.to_u32, mods, action, text: text))
  String.new(t.take_output)
end

describe TermUtil::Terminal do
  it "pushes, sets, queries and pops kitty keyboard flags" do
    t = term
    reply(t, "\e[>1u\e[?u").should eq "\e[?1u"
    reply(t, "\e[=8;2u\e[?u").should eq "\e[?9u"
    reply(t, "\e[=1;3u\e[?u").should eq "\e[?8u"
    reply(t, "\e[<u\e[?u").should eq "\e[?0u"
  end

  it "keeps separate flags for the alternate screen" do
    t = term
    t.feed("\e[>1u\e[?1049h")
    t.keyboard_flags.none?.should be_true
    t.feed("\e[?1049l")
    t.keyboard_flags.disambiguate?.should be_true
  end

  it "disambiguates keys" do
    t = term
    t.feed("\e[>1u")
    key(t, code: 'a'.ord, text: "a").should eq "a"
    key(t, code: 'c'.ord, mods: TermUtil::Mods::Control, text: "c").should eq "\e[99;5u"
    key(t, TermUtil::Key::Escape).should eq "\e[27u"
    key(t, TermUtil::Key::Return).should eq "\r"
    key(t, TermUtil::Key::Up).should eq "\e[A"
    key(t, TermUtil::Key::F5, mods: TermUtil::Mods::Shift).should eq "\e[15;2~"
  end

  it "reports release events and all keys" do
    t = term
    t.feed("\e[>11u")
    key(t, code: 'a'.ord, text: "a").should eq "\e[97u"
    key(t, code: 'a'.ord, text: "a", action: TermUtil::KeyAction::Release).should eq "\e[97;1:3u"
    key(t, TermUtil::Key::LeftShift, mods: TermUtil::Mods::None).should eq "\e[57441;2u"
  end

  it "sends modifyOtherKeys sequences" do
    t = term
    t.feed("\e[>4;2m")
    key(t, code: 'a'.ord, mods: TermUtil::Mods::Control, text: "a").should eq "\e[27;5;97~"
    key(t, TermUtil::Key::Return, mods: TermUtil::Mods::Shift).should eq "\e[27;2;13~"
    t.feed("\e[>4n")
    key(t, code: 'a'.ord, mods: TermUtil::Mods::Control, text: "a").should eq "\x01"
  end
end
