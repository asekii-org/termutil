require "./spec_helper"

private def hex(s : String) : String
  s.to_slice.hexstring
end

describe TermUtil::Terminal do
  describe "prompt clicks (OSC 133 A click_events)" do
    it "sends nothing unless the shell asked" do
      t = term(20, 5)
      t.feed("\e]133;A\a$ ")
      t.take_output
      t.click_prompt(4, 0).should be_false
      t.take_output.should be_empty
    end

    it "sends a left press with the screen row (click_events=1)" do
      t = term(20, 5)
      t.feed("\r\n\e]133;A;click_events=1\a$ abc")
      t.take_output
      t.click_prompt(3, 1).should be_true
      String.new(t.take_output).should eq "\e[<0;4;2M"
    end

    it "counts rows from the prompt (click_events=2)" do
      t = term(20, 5)
      t.feed("\r\n\e]133;A;click_events=2\a$ abc\r\nmore")
      t.take_output
      t.click_prompt(1, 2).should be_true
      String.new(t.take_output).should eq "\e[<0;2;2M"
    end

    it "counts from a secondary prompt (k=s)" do
      t = term(20, 5)
      t.feed("\e]133;A;click_events=2\a$ a\r\n\e]133;A;k=s\a> b")
      t.take_output
      t.click_prompt(2, 1).should be_true
      String.new(t.take_output).should eq "\e[<0;3;1M"
    end

    it "ignores clicks above the prompt, during output and on the alternate screen" do
      t = term(20, 5)
      t.feed("\r\n\e]133;A;click_events=1\a$ ")
      t.click_prompt(0, 0).should be_false
      t.feed("ls\r\n\e]133;C\a")
      t.click_prompt(0, 2).should be_false
      t.feed("\e]133;A;click_events=1\a$ \e[?1049h")
      t.click_prompt(0, 0).should be_false
      t.take_output.should be_empty
    end

    it "forgets click_events at a prompt without it" do
      t = term(20, 5)
      t.feed("\e]133;A;click_events=1\a$ \r\n\e]133;A\a$ ")
      t.click_prompt(0, 1).should be_false
    end

    it "marks prompt lines (OSC 133 P) and keeps secondary prompts in captures" do
      t = term(20, 5)
      t.feed("\e]133;A;click_events=1\a$ a\r\n\e]133;P;k=c\a> b")
      t.take_output
      t.click_prompt(0, 1).should be_true
      t.capture(:vt).should contain "\e]133;A;k=s\e\\"
    end
  end

  describe "command lines in OSC 133 C" do
    it "reads cmdline_url and the %q quoting of cmdline, and forgets them at the next prompt" do
      lines = [] of String?
      t = term
      t.feed("\e]133;A\a$ \e]133;C;cmdline_url=echo%20a%3Bb%20%C3%A9\a\e]133;D;0\a")
      t.command_line.should eq "echo a;b é"
      t.feed("\e]133;A\a$ \e]133;C;cmdline=echo\\ \\'x\\'\\ \\\"y\\\"\\ a\\;b\a\e]133;D;0\a")
      t.command_line.should eq %(echo 'x' "y" a;b)
      t.feed("\e]133;A\a$ \e]133;C;cmdline=$'ls\\n\\tdone \\x41\\101\\u00e9' 'q;r' \"s\\\"t\"\a\e]133;D;1\a")
      t.command_line.should eq "ls\n\tdone AAé q;r s\"t"
      t.feed("\e]133;A\a$ \e]133;C\a\e]133;D;0\a")
      t.command_line.should be_nil
      t.each_event { |ev| lines << ev.command_line if ev.is_a?(TermUtil::Terminal::Event::CommandFinished) }
      lines.should eq ["echo a;b é", %(echo 'x' "y" a;b), "ls\n\tdone AAé q;r s\"t", nil]
    end
  end

  describe "VS Code shell integration (OSC 633)" do
    it "marks prompts, output and exit codes like OSC 133" do
      t = term(20, 5)
      t.feed("\e]633;A\a$ ls\e]633;B\a\r\n\e]633;C\aout\r\n\e]633;D;2\a")
      kinds = [] of String
      codes = [] of Int32?
      t.each_event do |ev|
        kinds << ev.class.name.split("::").last
        codes << ev.exit_code if ev.is_a?(TermUtil::Terminal::Event::CommandFinished)
      end
      kinds.should contain "Prompt"
      codes.should eq [2]
      t.last_command_output.should eq "out\n"
    end

    it "reports the command line with its escapes undone (E)" do
      t = term
      t.feed("\e]633;E;echo a\\x3bb\\\\c;nonce\a")
      t.command_line.should eq "echo a;b\\c"
    end

    it "takes the directory from P;Cwd" do
      t = term
      t.feed("\e]633;P;Cwd=/tmp/a b\a")
      t.working_directory.should eq "file:///tmp/a%20b"
      ev = nil
      t.each_event { |e| ev = e if e.is_a?(TermUtil::Terminal::Event::WorkingDirectory) }
      ev.as(TermUtil::Terminal::Event::WorkingDirectory).path.should eq "/tmp/a b"
    end
  end

  describe "special colors (OSC 5, 105)" do
    it "sets, reports and resets them" do
      t = term
      t.feed("\e]5;0;#ff0000;4;rgb:00/ff/00\a")
      reply(t, "\e]5;0;?\a").should eq "\e]5;0;rgb:ffff/0000/0000\a"
      reply(t, "\e]5;4;?\e\\").should eq "\e]5;4;rgb:0000/ffff/0000\e\\"
      t.feed("\e]105;0\a")
      t.colors.changed?(TermUtil::Palette::SPECIAL_BOLD).should be_nil
      t.colors.changed?(TermUtil::Palette::SPECIAL_ITALIC).should_not be_nil
      t.feed("\e]105\a")
      t.colors.changed?(TermUtil::Palette::SPECIAL_ITALIC).should be_nil
    end
  end

  describe "reports" do
    it "reports grapheme cluster mode 2027 as always set" do
      reply(term, "\e[?2027$p").should eq "\e[?2027;3$y"
    end

    it "answers XTGETXRES" do
      t = term(30, 7, history: 500)
      out = reply(t, "\eP+Q#{hex("geometry")};#{hex("saveLines")};#{hex("nope")}\e\\")
      out.should eq "\eP1+R#{hex("geometry")}=#{hex("30x7")}\e\\" \
                    "\eP1+R#{hex("saveLines")}=#{hex("500")}\e\\" \
                    "\eP0+R#{hex("nope")}\e\\"
      reply(t, "\eP+Q#{hex("color1")}\e\\").should eq "\eP1+R#{hex("color1")}=#{hex("#cd0000")}\e\\"
    end

    it "allows window ops in XTGETXRES only when titles are reported" do
      q = "\eP+Q#{hex("allowWindowOps")}\e\\"
      reply(term, q).should eq "\eP1+R#{hex("allowWindowOps")}=#{hex("false")}\e\\"
      reply(term(report_titles: true), q).should eq "\eP1+R#{hex("allowWindowOps")}=#{hex("true")}\e\\"
    end

    it "reports its features (OSC 1337 Capabilities)" do
      t = term
      reply(t, "\e]1337;Capabilities\a").should eq "\e]1337;Capabilities=#{t.features}\a"
      t.features.should match /\AT3Cw/
      t.features.should_not contain "Aw"
      term(ambiguous: 2).features.should end_with "Aw"
    end

    it "reports the cell size (OSC 1337 ReportCellSize)" do
      t = term
      t.cell_pixels = {8, 17}
      reply(t, "\e]1337;ReportCellSize\e\\").should eq "\e]1337;ReportCellSize=17.0;8.0;1.0\e\\"
    end
  end
end

describe TermUtil::PTY do
  it "names the terminal and hides the variables of others" do
    ENV["KITTY_WINDOW_ID"] = "1"
    ENV["WEZTERM_UNIX_SOCKET"] = "x"
    ENV["LC_TERMINAL"] = "iTerm2"
    ENV["TERM_PROGRAM"] = "kitty"
    begin
      pty = TermUtil::PTY.new.spawn(["sh", "-c", "env"], env: {"TERM_FEATURES" => "T3"})
      out = IO::Memory.new
      buf = Bytes.new(4096)
      while (n = pty.read(buf)) > 0
        out.write(buf[0, n])
      end
      pty.wait
      pty.close
      vars = out.to_s.split(/\r?\n/)
      vars.should contain "TERM_PROGRAM=termutil"
      vars.should contain "TERM_PROGRAM_VERSION=#{TermUtil::Terminal::VERSION}"
      vars.should contain "TERM_FEATURES=T3"
      vars.any?(&.starts_with?(/KITTY_|WEZTERM_|LC_TERMINAL/)).should be_false
    ensure
      %w(KITTY_WINDOW_ID WEZTERM_UNIX_SOCKET LC_TERMINAL TERM_PROGRAM).each { |k| ENV.delete(k) }
    end
  end
end
