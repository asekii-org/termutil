require "./spec_helper"

alias SK = TermUtil::Terminal::SelectionKind

describe TermUtil::Terminal do
  describe "selection" do
    it "selects characters across rows and joins wrapped rows" do
      t = term(5, 3)
      t.feed("abcdefg\r\nxyz")
      t.select(1, 0)
      t.extend_selection(1, 2)
      t.selected_text.should eq "bcdefg\nxy"
    end

    it "selects backwards" do
      t = term(10, 2)
      t.feed("hello world")
      t.select(7, 0)
      t.extend_selection(2, 0)
      t.selected_text.should eq "llo wo"
    end

    it "selects words and lines" do
      t = term(12, 3)
      t.feed("one two-x\r\nthree")
      t.select(5, 0, SK::Words)
      t.selected_text.should eq "two-x"
      t.select(1, 1, SK::Lines)
      t.selected_text.should eq "three"
    end

    it "selects a block" do
      t = term(6, 3)
      t.feed("abcdef\r\nghijkl\r\nmnopqr")
      t.select(1, 0, SK::Block)
      t.extend_selection(2, 2)
      t.selected_text.should eq "bc\nhi\nno"
    end

    it "keeps the selection on its text while the screen scrolls" do
      t = term(5, 2)
      t.feed("aa\r\nbb")
      t.select(0, 1)
      t.extend_selection(1, 1)
      t.feed("\r\ncc")
      t.selected_text.should eq "bb"
    end

    it "selects everything and clears" do
      t = term(5, 2)
      t.feed("1\r\n2\r\n3")
      t.select_all
      t.selected_text.should eq "1\n2\n3"
      t.clear_selection
      t.selection?.should be_false
    end

    it "reports the selected columns of a row" do
      t = term(5, 2)
      t.feed("abcde")
      t.select(1, 0)
      t.extend_selection(3, 0)
      t.selection_span(t.view_ref(0)).should eq({1, 3})
      t.selection_span(t.view_ref(1)).should be_nil
    end
  end

  describe "search" do
    it "finds matches from the bottom up and scrolls to them" do
      t = term(10, 2)
      t.feed("foo 1\r\nbar\r\nfoo 2\r\nbaz\r\nqux")
      t.search("foo").should be_true
      t.view_offset.should be > 0
      (0...t.rows).any? { |y| t.search_spans(t.view_ref(y)).any?(&.[2]) }.should be_true
      t.search_next.should be_true
      t.search_next.should be_false
      t.search_next(false).should be_true
    end

    it "ignores case for lowercase queries only" do
      t = term(10, 2)
      t.feed("Hello")
      t.search("hello").should be_true
      t.search("HELLO").should be_false
      t.search(/H.l+o/).should be_true
    end

    it "finds text across wrapped rows" do
      t = term(4, 3)
      t.feed("abcdefgh")
      t.search("cdef").should be_true
      t.search_spans(t.view_ref(0)).should eq [{2, 3, true}]
      t.search_spans(t.view_ref(1)).should eq [{0, 1, true}]
    end
  end
end
