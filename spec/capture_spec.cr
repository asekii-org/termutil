require "./spec_helper"

# Feeds *t*'s VT capture to a fresh terminal of the same size and checks
# that it holds the same cells, history, cursor and capture.
def round_trip(t : TermUtil::Terminal) : TermUtil::Terminal
  vt = t.capture(:vt)
  copy = TermUtil::Terminal.new(t.cols, t.rows)
  copy.feed(vt)
  copy.history_size.should eq t.history_size
  t.rows.times do |y|
    t.cols.times { |x| copy.cell(x, y).should eq t.cell(x, y) }
  end
  copy.cursor.should eq t.cursor
  copy.cursor_visible?.should eq t.cursor_visible?
  copy.cursor_style.should eq t.cursor_style
  copy.capture.should eq t.capture
  copy.capture(:html).should eq t.capture(:html)
  copy.capture(:vt).should eq vt
  copy
end

describe TermUtil::Terminal do
  describe "#text_range" do
    it "returns text across rows, joining wrapped ones" do
      t = term(5, 3)
      t.feed("abcdefg\r\nxyz")
      t.text_range({1, 0}, {1, 2}).should eq "bcdefg\nxy"
      t.text_range({1, 2}, {1, 0}).should eq "bcdefg\nxy"
    end

    it "reaches into history with negative rows" do
      t = term(5, 2)
      t.feed("one\r\ntwo\r\nthree\r\nfour")
      t.history_size.should eq 2
      t.text_range({0, -2}, {4, 1}).should eq "one\ntwo\nthree\nfour"
    end
  end

  describe "#capture" do
    it "writes plain text with history unless told not to" do
      t = term(5, 2)
      t.feed("one\r\ntwo\r\nthree")
      t.capture.should eq "one\ntwo\nthree"
      t.capture(history: false).should eq "two\nthree"
    end

    it "writes styled HTML" do
      t = term(8, 1)
      t.feed("\e[1;38;2;1;2;3ma<\e[0m\e]8;;http://x?a&b\e\\b\e]8;;\e\\")
      html = t.capture(:html)
      html.should start_with %(<pre style="color:)
      html.should contain %(color:#010203;font-weight:bold;">a&lt;</span>)
      html.should contain %(<a href="http://x?a&amp;b"><span style="color:)
      html.should end_with "</pre>"
    end

    it "writes to an IO" do
      t = term(5, 1)
      t.feed("hi")
      io = IO::Memory.new
      t.capture(io)
      io.to_s.should eq "hi"
    end
  end

  describe "VT capture" do
    it "round trips styles, colors and hyperlinks" do
      t = term(20, 4)
      t.feed("\e[1;3;4:3;58;5;9;38;5;196;48;2;10;20;30mstyled\e[0m plain\r\n")
      t.feed("\e[7;9;53mrev\e[0m \e]8;id=a;http://x\e\\link\e]8;;\e\\\r\n")
      t.feed("\e[44m\e[K\e[0mbg row")
      round_trip(t)
    end

    it "round trips wide characters, clusters and wraps" do
      t = term(5, 3)
      t.feed("abcd世界e\r\nab\u{1F468}‍\u{1F469}x\r\naé")
      t.feed("abcdefghijk")
      round_trip(t)
    end

    it "round trips history" do
      t = term(6, 3)
      20.times { |i| t.feed("\e[3#{i % 8}mline#{i}\r\n") }
      t.feed("\e[0mlast")
      copy = round_trip(t)
      copy.capture.should eq t.capture
    end

    it "round trips the cursor, its pending wrap, pen, visibility and shape" do
      t = term(5, 2)
      t.feed("abcde\e[5 q\e[?25l\e[32;41m")
      copy = round_trip(t)
      t.feed("x")
      copy.feed("x")
      copy.capture(:vt).should eq t.capture(:vt)
    end

    it "round trips shell integration marks and line sizes" do
      t = term(10, 4)
      t.feed("\e]133;A\e\\$ ls\r\n\e]133;C\e\\out\r\n\e]133;D;2\e\\\e#6wide\r\n\e#3big")
      round_trip(t)
    end

    it "round trips a wide character wrapping from the last column" do
      t = term(5, 2)
      t.feed("abcd世x")
      round_trip(t)
    end
  end

  describe "#capture with state" do
    it "recreates both screens, modes and margins" do
      t = term(10, 5)
      t.feed("main\r\nscreen\e[?2004h\e[?1000h\e[?1049h\e[2;4r\e[?6h\e[2;3Halt")
      vt = t.capture(:vt, state: true)
      copy = term(10, 5)
      copy.feed(vt)
      copy.mode?(TermUtil::Terminal::Mode::AltScreen).should be_true
      copy.mode?(TermUtil::Terminal::Mode::BracketedPaste).should be_true
      copy.mode?(TermUtil::Terminal::Mode::Origin).should be_true
      copy.mouse_tracking?.should be_true
      copy.cursor.should eq t.cursor
      copy.capture.should eq t.capture
      copy.feed("\e[?1049l")
      t.feed("\e[?1049l")
      copy.capture.should eq t.capture
      copy.cursor.should eq t.cursor
    end

    it "carries the titles" do
      t = term(10, 2)
      t.feed("\e]2;build: ok\a\e]1;icon\a")
      copy = term(10, 2)
      copy.feed(t.capture(:vt, state: true))
      copy.title.should eq "build: ok"
      copy.icon_title.should eq "icon"
    end

    it "matches the stateless capture without changes" do
      t = term(6, 2)
      t.feed("hi")
      t.capture(:vt, state: true).should eq t.capture(:vt)
    end
  end
end
