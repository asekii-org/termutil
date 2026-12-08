require "./spec_helper"

private class Recorder
  getter log = [] of String

  def print(rune : UInt32) : Nil
    @log << "print #{rune.unsafe_chr}"
  end

  def print_ascii(bytes : Bytes) : Nil
    @log << "ascii #{String.new(bytes)}"
  end

  def execute(byte : UInt8) : Nil
    @log << "exec #{byte}"
  end

  def esc_dispatch(inter : UInt32, final : UInt8) : Nil
    @log << "esc #{inter} #{final.unsafe_chr}"
  end

  def csi_dispatch(params : TermUtil::VT::Params, prefix : UInt8, inter : UInt32, final : UInt8) : Nil
    @log << "csi #{prefix.unsafe_chr if prefix > 0}#{params} #{inter} #{final.unsafe_chr}"
  end

  def osc_dispatch(data : Bytes, bell : Bool) : Nil
    @log << "osc #{String.new(data)} #{bell}"
  end

  def dcs_hook(params : TermUtil::VT::Params, prefix : UInt8, inter : UInt32, final : UInt8) : Nil
    @log << "hook #{params} #{inter} #{final.unsafe_chr}"
  end

  def dcs_put(byte : UInt8) : Nil
    @log << "put #{byte.unsafe_chr}"
  end

  def dcs_unhook : Nil
    @log << "unhook"
  end

  def apc_dispatch(data : Bytes) : Nil
    @log << "apc #{String.new(data)}"
  end
end

private def parse(*chunks : String) : Array(String)
  r = Recorder.new
  p = TermUtil::VT::Parser.new
  chunks.each { |c| p.feed(c.to_slice, r) }
  r.log
end

describe TermUtil::VT::Parser do
  it "passes ASCII runs whole and decodes UTF-8" do
    parse("abéc").should eq ["ascii ab", "print é", "ascii c"]
  end

  it "decodes UTF-8 split across feeds" do
    parse("\xe6", "\xbc\xa2").should eq ["print 漢"]
  end

  it "replaces bad UTF-8 and keeps the byte after it" do
    parse("\xe6a").should eq ["print \u{fffd}", "ascii a"]
    parse("\xff").should eq ["print \u{fffd}"]
  end

  it "dispatches CSI with private markers, sub-parameters and intermediates" do
    parse("\e[?1;2:3$p").should eq ["csi ?1;2:3 36 p"]
    parse("\e[;5H").should eq ["csi ;5 0 H"]
  end

  it "dispatches CSI arriving in pieces" do
    parse("\e[3", "8;5;1", "96m").should eq ["csi 38;5;196 0 m"]
  end

  it "executes controls inside a CSI" do
    parse("\e[1\n;2H").should eq ["exec 10", "csi 1;2 0 H"]
  end

  it "ignores malformed CSI" do
    parse("\e[1?2Hx").should eq ["ascii x"]
  end

  it "dispatches ESC with intermediates" do
    parse("\e(0\e#8").should eq ["esc 40 0", "esc 35 8"]
  end

  it "ends OSC with BEL or ST and drops it on CAN" do
    parse("\e]0;hi\a").should eq ["osc 0;hi true"]
    parse("\e]2;x\e\\").should eq ["osc 2;x false", "esc 0 \\"]
    parse("\e]2;x\x18y").should eq ["exec 24", "ascii y"]
  end

  it "passes DCS data through" do
    parse("\eP1$qm\e\\").should eq ["hook 1 36 q", "put m", "unhook", "esc 0 \\"]
  end

  it "passes APC strings and ignores SOS and PM" do
    parse("\e_Gabc\e\\z").should eq ["apc Gabc", "esc 0 \\", "ascii z"]
    parse("\e^pm\e\\\eXsos\e\\").should eq ["esc 0 \\", "esc 0 \\"]
  end
end
