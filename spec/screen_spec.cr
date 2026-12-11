require "./spec_helper"

alias M = TermUtil::Terminal::Mode

describe TermUtil::Terminal do
  describe "printing" do
    it "wraps at the right margin and marks the row wrapped" do
      t = term(5, 3)
      t.feed("abcdefg")
      lines(t).should eq ["abcde", "fg", ""]
      t.cell(4, 0).attr.wrap?.should be_true
    end

    it "holds the cursor on the last column until the next character" do
      t = term(5, 3)
      t.feed("abcde")
      t.cursor.should eq({4, 0})
      t.feed("\r")
      t.cursor.should eq({0, 0})
    end

    it "overwrites the last column without autowrap" do
      t = term(5, 2)
      t.feed("\e[?7labcdefg")
      lines(t).should eq ["abcdg", ""]
    end

    it "takes two columns for wide characters and wraps them whole" do
      t = term(5, 2)
      t.feed("ab漢字")
      lines(t).should eq ["ab漢", "字"]
      t.cell(2, 0).attr.wide?.should be_true
      t.cell(3, 0).attr.wdummy?.should be_true
    end

    it "joins combining marks and emoji sequences into one cell" do
      t = term(10, 2)
      t.feed("éx \u{1F469}‍\u{1F4BB}!")
      t.cell(0, 0).cluster.should eq "é"
      t.cell(1, 0).rune.should eq 'x'.ord
      t.cell(3, 0).cluster.should eq "\u{1F469}‍\u{1F4BB}"
      t.cell(5, 0).rune.should eq '!'.ord
    end

    it "keeps repeated and long clusters apart" do
      t = term(10, 2)
      zalgo = "Z" + "\u{0335}" * 40
      t.feed("e\u{0301}e\u{0301}\u{0302}e\u{0301}#{zalgo}e\u{0302}")
      t.cell(0, 0).cluster.should eq "e\u{0301}"
      t.cell(1, 0).cluster.should eq "e\u{0301}\u{0302}"
      t.cell(2, 0).cluster.should eq "e\u{0301}"
      t.cell(3, 0).cluster.should eq zalgo
      t.cell(4, 0).cluster.should eq "e\u{0302}"
    end

    it "keeps clusters right on pages that reuse a dropped page's map" do
      t = term(512, 2, history: 10) # 32 rows a page
      2000.times { |i| t.feed("#{i % 10}\u{0301}\r\n") }
      t.feed("a\u{0308}")
      t.cell(0, 1).cluster.should eq "a\u{0308}"
      t.cell(0, 0).cluster.should eq "9\u{0301}"
      t.cell(0, -1).cluster.should eq "8\u{0301}"
    end

    it "widens a cell for VS16" do
      t = term(10, 2)
      t.feed("❤️a")
      t.cell(0, 0).attr.wide?.should be_true
      t.cell(2, 0).rune.should eq 'a'.ord
    end

    it "blanks the other half of a wide cell it overwrites" do
      t = term(6, 1)
      t.feed("漢\e[2Gx")
      t.row_text(0).should eq " x"
      t.cell(0, 0).rune.should eq 0
    end

    it "inserts in insert mode" do
      t = term(6, 1)
      t.feed("abcd\r\e[4hXY")
      t.row_text(0).should eq "XYabcd"
    end

    it "repeats the last character (REP)" do
      t = term(10, 1)
      t.feed("a\e[3b")
      t.row_text(0).should eq "aaaa"
    end
  end

  describe "character sets" do
    it "maps DEC special graphics in G0" do
      t = term(10, 1)
      t.feed("\e(0lqk\e(Bq")
      t.row_text(0).should eq "┌─┐q"
    end

    it "shifts G1 in with SO and out with SI" do
      t = term(10, 1)
      t.feed("\e)0a\x0eq\x0fq")
      t.row_text(0).should eq "a─q"
    end

    it "applies a single shift to one character" do
      t = term(10, 1)
      t.feed("\e*0\eNqq")
      t.row_text(0).should eq "─q"
    end

    it "maps national replacement sets" do
      t = term(10, 1)
      t.feed("\e(K[\\]")
      t.row_text(0).should eq "ÄÖÜ"
    end

    it "maps ISO Latin-1 as a 96-character set" do
      t = term(10, 1)
      t.feed("\e-A\x0e\x41")
      t.row_text(0).should eq "Á"
    end
  end

  describe "cursor movement" do
    it "moves with CUU, CUD, CUF, CUB and stops at the edges" do
      t = term(10, 5)
      t.feed("\e[3;3H\e[A\e[2C\e[10B\e[20D")
      t.cursor.should eq({0, 4})
    end

    it "positions relative to the margins in origin mode" do
      t = term(10, 6)
      t.feed("\e[2;5r\e[?6h\e[1;1Hx\e[10;1H")
      t.row_text(1).should eq "x"
      t.cursor.should eq({0, 4})
    end

    it "tabs to stops and clears them" do
      t = term(20, 1)
      t.feed("\ta\e[3g\r\tb")
      t.row_text(0).should eq "        a          b"
      t.cursor.should eq({19, 0})
    end

    it "sets tab stops with HTS and goes back with CBT" do
      t = term(20, 1)
      t.feed("\e[3g\e[4G\eH\e[10G\eH\r\t\t")
      t.cursor.should eq({9, 0})
      t.feed("\e[Z")
      t.cursor.should eq({3, 0})
    end

    it "wraps backwards with reverse wraparound" do
      t = term(5, 3)
      t.feed("\e[2;1H\e[?45h\b")
      t.cursor.should eq({4, 0})
    end

    it "saves and restores the cursor with its pen" do
      t = term(10, 3)
      t.feed("\e[2;3H\e[1m\e7\e[0m\e[H\e8x")
      t.cursor.should eq({3, 1})
      t.cell(2, 1).attr.bold?.should be_true
    end
  end

  describe "scrolling" do
    it "scrolls the whole screen into the history" do
      t = term(5, 3)
      t.feed("1\r\n2\r\n3\r\n4")
      lines(t).should eq ["2", "3", "4"]
      t.history_size.should eq 1
    end

    it "scrolls within top and bottom margins without history" do
      t = term(5, 4)
      t.feed("a\r\nb\r\nc\r\nd\e[2;3r\e[3;1H\n")
      lines(t).should eq ["a", "c", "", "d"]
      t.history_size.should eq 0
    end

    it "scrolls within left and right margins" do
      t = term(5, 3)
      t.feed("abcde\r\nfghij\r\nklmno\e[?69h\e[2;4s\e[3;2H\n")
      t.row_text(0).should eq "aghie"
      t.row_text(1).should eq "flmnj"
      t.row_text(2).should eq "k   o"
    end

    it "reverse indexes at the top margin" do
      t = term(5, 3)
      t.feed("a\r\nb\e[H\eM")
      lines(t).should eq ["", "a", "b"]
    end

    it "scrolls with SU and SD" do
      t = term(5, 3)
      t.feed("a\r\nb\r\nc\e[T")
      lines(t).should eq ["", "a", "b"]
      t.feed("\e[2S")
      lines(t).should eq ["b", "", ""]
    end

    it "scrolls columns with SL, SR, DECBI and DECFI" do
      t = term(5, 1)
      t.feed("abcde\e[2 @")
      t.row_text(0).should eq "cde"
      t.feed("\e[1 A")
      t.row_text(0).should eq " cde"
      t.feed("\e[1G\e6")
      t.row_text(0).should eq "  cde"
      t.feed("\e[5G\e9")
      t.row_text(0).should eq " cde"
    end
  end

  describe "editing" do
    it "inserts and deletes characters" do
      t = term(6, 1)
      t.feed("abcdef\e[3G\e[2@")
      t.row_text(0).should eq "ab  cd"
      t.feed("\e[3P")
      t.row_text(0).should eq "abd"
    end

    it "erases characters" do
      t = term(6, 1)
      t.feed("abcdef\e[2G\e[3X")
      t.row_text(0).should eq "a   ef"
    end

    it "inserts and deletes lines in the scrolling region" do
      t = term(3, 4)
      t.feed("a\r\nb\r\nc\r\nd\e[2H\e[L")
      lines(t).should eq ["a", "", "b", "c"]
      t.feed("\e[2M")
      lines(t).should eq ["a", "c", "", ""]
    end

    it "inserts and deletes columns" do
      t = term(4, 2)
      t.feed("abcd\r\nefgh\e[1;2H\e['}")
      lines(t).should eq ["a bc", "e fg"]
      t.feed("\e[2'~")
      lines(t).should eq ["ac", "eg"]
    end

    it "erases lines and the display" do
      t = term(4, 3)
      t.feed("abcd\r\nefgh\r\nijkl\e[2;2H\e[K")
      lines(t).should eq ["abcd", "e", "ijkl"]
      t.feed("\e[1J")
      lines(t).should eq ["", "", "ijkl"]
      t.feed("\e[2J")
      lines(t).should eq ["", "", ""]
    end

    it "spares protected cells in selective erases only" do
      t = term(6, 1)
      t.feed("a\e[1\"qbc\e[0\"qd\e[?2K")
      t.row_text(0).should eq " bc"
      t.feed("\e[2K")
      t.row_text(0).should eq ""
    end

    it "erases with the background color" do
      t = term(4, 1)
      t.feed("\e[44m\e[2K")
      t.cell(2, 0).bg.should eq 4
    end

    it "fills the screen with E (DECALN)" do
      t = term(3, 2)
      t.feed("\e#8")
      lines(t).should eq ["EEE", "EEE"]
    end
  end

  describe "rectangles" do
    it "fills, erases and copies rectangles" do
      t = term(5, 3)
      t.feed("\e[120;1;2;2;4$x")
      lines(t).should eq [" xxx", " xxx", ""]
      t.feed("\e[2;2;2;3$z")
      lines(t).should eq [" xxx", "   x", ""]
      t.feed("\e[2;4;2;4;1;3;1;1$v")
      lines(t).should eq [" xxx", "   x", "x"]
    end

    it "changes attributes in a rectangle or the stream" do
      t = term(4, 2)
      t.feed("abcdefgh\e[1;2;2;3;1$r")
      t.cell(1, 0).attr.bold?.should be_true
      t.cell(3, 0).attr.bold?.should be_false
      t.cell(0, 1).attr.bold?.should be_false
      t.feed("\e[1*x\e[1;3;2;1;4$r")
      t.cell(3, 0).attr.underline?.should be_true
      t.cell(0, 1).attr.underline?.should be_true
      t.cell(1, 1).attr.underline?.should be_false
    end

    it "reverses attributes in a rectangle" do
      t = term(4, 1)
      t.feed("\e[7mab\e[0mcd\e[1;1;1;4;7$t")
      t.cell(0, 0).attr.reverse?.should be_false
      t.cell(2, 0).attr.reverse?.should be_true
    end
  end

  describe "line sizes" do
    it "halves the columns of double width rows" do
      t = term(6, 2)
      t.feed("\e#6abcdef")
      t.row_text(0).should eq "abc"
      t.row_text(1).should eq "def"
    end
  end

  describe "SGR" do
    it "sets and resets renditions" do
      t = term(10, 1)
      t.feed("\e[1;3;4:3;9;53mx\e[22;23;24;29;55my")
      a = t.cell(0, 0).attr
      a.bold?.should be_true
      a.italic?.should be_true
      a.underline_style.curly?.should be_true
      a.struck?.should be_true
      t.cell(0, 0).overline.should be_true
      t.cell(1, 0).attr.should eq TermUtil::Attr::None
    end

    it "takes indexed and true colors with semicolons or colons" do
      t = term(10, 1)
      t.feed("\e[38;5;196;48;2;1;2;3mx\e[38:2::4:5:6;58:5:9my\e[39;49;59mz")
      t.cell(0, 0).fg.should eq 196
      t.cell(0, 0).bg.should eq TermUtil::TrueColor.pack(1, 2, 3)
      t.cell(1, 0).fg.should eq TermUtil::TrueColor.pack(4, 5, 6)
      t.cell(1, 0).ul_color.should eq 9
      t.cell(2, 0).fg.should eq TermUtil::Palette::FOREGROUND
      t.cell(2, 0).ul_color.should eq TermUtil::Palette::UNSET
    end

    it "takes bright colors" do
      t = term(10, 1)
      t.feed("\e[91;102mx")
      t.cell(0, 0).fg.should eq 9
      t.cell(0, 0).bg.should eq 10
    end
  end

  describe "screens and pages" do
    it "switches to the alternate screen and back with the cursor" do
      t = term(5, 2)
      t.feed("main\e[?1049hal\e[?1049l")
      t.row_text(0).should eq "main"
      t.cursor.should eq({4, 0})
      t.feed("\e[?1049h")
      t.row_text(0).should eq ""
    end

    it "writes to other pages and shows the cursor's page" do
      t = term(5, 2)
      t.feed("one\e[Utwo")
      t.row_text(0).should eq "two"
      t.feed("\e[V")
      t.row_text(0).should eq "one"
      t.feed("\e[2 P")
      t.row_text(0).should eq "two"
    end

    it "copies rectangles between pages" do
      t = term(5, 2)
      t.feed("abc\e[2 P\e[1;1;1;3;1;2;1;2$v")
      t.row_text(1).should eq "abc"
    end

    it "writes the status line" do
      t = term(10, 4)
      t.feed("\e[2$~")
      t.rows.should eq 3
      t.feed("\e[1$}status\e[0$}main")
      t.status_text.should eq "status"
      t.row_text(0).should eq "main"
      t.feed("\e[0$~")
      t.rows.should eq 4
    end
  end

  describe "resets" do
    it "resets everything with RIS" do
      t = term(5, 2)
      t.feed("\e[1mab\e[?7l\e(0\ec")
      lines(t).should eq ["", ""]
      t.mode?(M::Autowrap).should be_true
      t.feed("q")
      t.cell(0, 0).attr.bold?.should be_false
      t.row_text(0).should eq "q"
    end

    it "keeps the text on a soft reset" do
      t = term(5, 2)
      t.feed("ab\e[2;3r\e[?6h\e[4h\e[!p")
      t.row_text(0).should eq "ab"
      t.mode?(M::Insert).should be_false
      t.mode?(M::Origin).should be_false
    end
  end

  describe "VT52 mode" do
    it "moves with VT52 sequences and returns to ANSI" do
      t = term(10, 5)
      t.feed("\e[?2l\eY\x22\x25x\eA\eDy\e<\e[1;1Hz")
      t.row_text(2).should eq "     x"
      t.row_text(1).should eq "     y"
      t.row_text(0).should eq "z"
    end

    it "identifies as a VT52" do
      t = term
      reply(t, "\e[?2l\eZ").should eq "\e/Z"
    end
  end

  describe "resizing" do
    it "rewraps the text when the columns change" do
      t = term(6, 3)
      t.feed("abcdefgh\r\nxy")
      t.resize(4, 3)
      lines(t).should eq ["abcd", "efgh", "xy"]
      t.cursor.should eq({2, 2})
      t.resize(10, 3)
      lines(t).should eq ["abcdefgh", "xy", ""]
      t.cursor.should eq({2, 1})
    end

    it "cuts the alternate screen at the bottom when the rows shrink" do
      t = term(5, 4)
      t.feed("\e[?1049h1\r\n2\r\n3\r\n4\e[H")
      t.resize(5, 2)
      lines(t).should eq ["1", "2"]
      t.resize(5, 4)
      lines(t).should eq ["1", "2", "", ""]
    end

    it "pulls history back when the rows grow" do
      t = term(5, 2)
      t.feed("1\r\n2\r\n3")
      t.resize(5, 3)
      lines(t).should eq ["1", "2", "3"]
      t.cursor.should eq({1, 2})
    end
  end

  describe "the view" do
    it "scrolls into the history and back" do
      t = term(5, 2)
      t.feed("1\r\n2\r\n3\r\n4")
      t.scroll_view(2)
      t.view_offset.should eq 2
      rows = [] of String
      t.each_view_row { |_, ref| rows << TermUtil::Terminal::Screen.cell(ref, 0).rune.unsafe_chr.to_s }
      rows.should eq ["1", "2"]
      t.cursor_visible?.should be_false
      t.scroll_to_bottom
      t.view_offset.should eq 0
    end
  end

  describe "reading rows" do
    it "reads history rows at negative y" do
      t = term(5, 2)
      t.feed("\e[1ma\e[m\r\nb\r\nc\r\nd")
      t.history_size.should eq 2
      t.row_text(-2).should eq "a"
      t.row_text(-1).should eq "b"
      t.row_text(0).should eq "c"
      t.cell(0, -2).attr.bold?.should be_true
      t.cell(0, -1).rune.should eq 'b'.ord
    end

    it "raises IndexError outside history and screen" do
      t = term(5, 2)
      t.feed("a\r\nb\r\nc")
      expect_raises(IndexError) { t.row_text(-2) }
      expect_raises(IndexError) { t.row_text(2) }
      expect_raises(IndexError) { t.cell(0, -2) }
      expect_raises(IndexError) { t.cell(5, 0) }
      expect_raises(IndexError) { t.cell(-1, 0) }
    end
  end
end
