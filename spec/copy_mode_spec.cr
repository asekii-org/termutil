require "./spec_helper"

alias CM = TermUtil::Terminal::CopyMotion

describe TermUtil::Terminal do
  describe "copy mode" do
    it "starts at the cursor and ends" do
      t = term(10, 3)
      t.feed("ab\r\ncd")
      t.copy_mode?.should be_false
      t.copy_cursor.should be_nil
      t.copy_start
      t.copy_mode?.should be_true
      t.copy_cursor.should eq({2, 1})
      t.copy_stop
      t.copy_mode?.should be_false
    end

    it "moves by columns and rows, clamped" do
      t = term(5, 3)
      t.feed("abc\r\ndef")
      t.copy_start
      t.copy_move(CM::Left, 2)
      t.copy_cursor.should eq({1, 1})
      t.copy_move(CM::Up, 5)
      t.copy_cursor.should eq({1, 0})
      t.copy_move(CM::Right, 9)
      t.copy_cursor.should eq({4, 0})
    end

    it "moves by words across rows and wrapped rows" do
      t = term(8, 3)
      t.feed("one two-x\r\n  three")
      t.copy_start
      t.copy_move(CM::Top)
      t.copy_cursor.should eq({0, 0})
      t.copy_move(CM::WordNext)
      t.copy_cursor.should eq({4, 0})
      t.copy_move(CM::WordEnd)
      t.copy_cursor.should eq({0, 1})
      t.copy_move(CM::WordNext)
      t.copy_cursor.should eq({2, 2})
      t.copy_move(CM::WordEnd)
      t.copy_cursor.should eq({6, 2})
      t.copy_move(CM::WordPrevious)
      t.copy_cursor.should eq({2, 2})
      t.copy_move(CM::WordPrevious)
      t.copy_cursor.should eq({4, 0})
      t.copy_move(CM::WordPrevious, 2)
      t.copy_cursor.should eq({0, 0})
    end

    it "goes to line ends, view rows, the top and the bottom" do
      t = term(10, 4)
      t.feed("  ab cd\r\nxy\r\n")
      t.copy_start
      t.copy_move(CM::Top)
      t.copy_cursor.should eq({2, 0})
      t.copy_move(CM::LineEnd)
      t.copy_cursor.should eq({6, 0})
      t.copy_move(CM::LineStart)
      t.copy_cursor.should eq({0, 0})
      t.copy_move(CM::LineText)
      t.copy_cursor.should eq({2, 0})
      t.copy_move(CM::Bottom)
      t.copy_cursor.should eq({0, 1})
      t.copy_move(CM::ViewBottom)
      t.copy_cursor.should eq({0, 3})
    end

    it "scrolls the view to keep the cursor in it" do
      t = term(5, 2, history: 50)
      t.feed((1..10).join("\r\n"))
      t.copy_start
      t.copy_move(CM::Up, 4)
      t.view_offset.should eq 3
      t.copy_cursor.should eq({2, 0})
      t.copy_move(CM::Top)
      t.copy_cursor.should eq({0, 0})
      t.view_offset.should eq 8
      t.copy_move(CM::PageDown)
      t.view_offset.should eq 7
      t.copy_move(CM::Bottom)
      t.view_offset.should eq 0
      t.copy_cursor.should eq({0, 1})
    end

    it "jumps between prompts" do
      t = term(10, 6)
      t.feed("\e]133;A\e\\$ a\r\nout\r\n\e]133;A\e\\$ b\r\nout\r\n")
      t.copy_start
      t.copy_move(CM::PreviousPrompt)
      t.copy_cursor.should eq({0, 2})
      t.copy_move(CM::PreviousPrompt)
      t.copy_cursor.should eq({0, 0})
      t.copy_move(CM::NextPrompt)
      t.copy_cursor.should eq({0, 2})
    end

    it "selects from the cursor, by characters, lines and blocks" do
      t = term(10, 3)
      t.feed("hello world\r\nabc")
      t.copy_start
      t.copy_move(CM::Top)
      t.copy_select
      t.copy_move(CM::WordEnd)
      t.selected_text.should eq "hello"
      t.copy_select(TermUtil::Terminal::SelectionKind::Lines)
      t.selected_text.should eq "hello world"
      t.copy_move(CM::Down, 2)
      t.copy_select(TermUtil::Terminal::SelectionKind::Block)
      t.selected_text.should eq "hello\nd\nabc"
      t.copy_select(TermUtil::Terminal::SelectionKind::Block)
      t.selection?.should be_false
    end

    it "moves to a pointed cell, scrolling and extending the selection" do
      t = term(10, 2)
      t.feed("one\r\ntwo\r\nthree\r\nfour")
      t.copy_point(1, 0)
      t.copy_cursor.should be_nil
      t.copy_start
      t.copy_point(1, 0)
      t.copy_cursor.should eq({1, 0})
      t.copy_select
      t.copy_point(2, 1)
      t.selected_text.should eq "hree\nfou"
      t.copy_point(0, -1)
      t.copy_cursor.should eq({0, 0})
      t.view_offset.should eq 1
      t.selected_text.should eq "two\nth"
      t.copy_point(99, 99)
      t.copy_cursor.should eq({9, 1})
    end

    it "finds search matches from the cursor" do
      t = term(10, 4)
      t.feed("foo 1\r\nbar\r\nfoo 2\r\nbaz")
      t.search("foo").should be_true
      t.copy_start
      t.copy_find.should be_true
      t.copy_cursor.should eq({0, 2})
      t.copy_find.should be_true
      t.copy_cursor.should eq({0, 0})
      t.copy_find.should be_false
      t.copy_find(backward: false).should be_true
      t.copy_cursor.should eq({0, 2})
    end

    it "goes off when the alternate screen comes" do
      t = term(10, 3)
      t.copy_start
      t.feed("\e[?1049h")
      t.copy_mode?.should be_false
    end
  end
end
