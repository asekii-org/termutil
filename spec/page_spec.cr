require "./spec_helper"

alias T = TermUtil::Terminal

describe T::PageList do
  it "keeps no more history than its limit" do
    list = T::PageList.new(10, 3, 5)
    1000.times { list.scroll_up(T::Packed::EMPTY) }
    list.history.should eq 5
    list.total.should be < 3 + 5 + T::Page.capacity_for(10) + 1
  end

  it "keeps tracked pins on their rows while scrolling" do
    list = T::PageList.new(10, 3, 100)
    list[2].page.write(list[2].row, 0, T::Packed.new('x'.ord.to_u32, 0_u16))
    pin = list.pin(0, 2)
    2.times { list.scroll_up(T::Packed::EMPTY) }
    (list.index(pin.ref) - list.active_top).should eq 0
    pin.ref[0].rune.should eq 'x'.ord
  end

  it "compresses old pages when told and reads them back" do
    list = T::PageList.new(10, 2, 10_000)
    first = list[0]
    first.page.write(first.row, 3, T::Packed.new('q'.ord.to_u32, 0_u16))
    (T::Page.capacity_for(10) * 5).times { list.scroll_up(T::Packed::EMPTY) }
    first.page.frozen?.should be_false
    list.compact
    first.page.frozen?.should be_true
    list.tail.frozen?.should be_false
    first[3].rune.should eq 'q'.ord
  end

  it "leaves 128 old pages uncompressed while output comes, then the oldest compress" do
    list = T::PageList.new(10, 2, 1_000_000)
    rows = T::Page.capacity_for(10)
    (rows * 132).times { list.scroll_up(T::Packed::EMPTY) }
    pages = [] of T::Page
    page = list.head
    while page
      pages << page
      page = page.next
    end
    pages.count(&.frozen?).should be > 0
    pages.count { |p| !p.frozen? }.should be <= 128 + 3
    pages.first.frozen?.should be_true
    pages.last(128).none?(&.frozen?).should be_true
  end

  it "compresses pages read from the history again" do
    list = T::PageList.new(10, 2, 10_000)
    (T::Page.capacity_for(10) * 12).times { list.scroll_up(T::Packed::EMPTY) }
    list.compact
    pages = [] of T::Page
    page = list.head
    while page
      pages << page
      page = page.next
    end
    pages.each { |p| p[0, 0] }
    pages.count { |p| !p.frozen? }.should be <= 4 + 3
    pages.first.frozen?.should be_true
  end

  it "compacts a terminal's history and still reads it" do
    t = T.new(10, 2, T::Options.new(history: 100_000))
    t.feed((1..20_000).map { |i| "l#{i}\r\n" }.join)
    t.compact
    t.text_range({0, -t.history_size}, {9, -t.history_size}).should eq "l1"
    t.text_range({0, -1}, {9, -1}).should eq "l19999"
  end

  it "keeps the pages of a tall screen decompressed" do
    list = T::PageList.new(10, T::Page.capacity_for(10) * 5, 10_000)
    (T::Page.capacity_for(10) * 3).times { list.scroll_up(T::Packed::EMPTY) }
    (0...list.rows).each { |y| list[y].page.frozen?.should be_false }
  end
end

describe T::StyleSet do
  it "counts uses and frees unused styles" do
    set = T::StyleSet.new(T::Style::DEFAULT)
    style = T::Style.new(fg: 1_u32)
    id = set.add(style)
    set.add(style).should eq id
    set.size.should eq 1
    set.release(id)
    set.release(id)
    set.size.should eq 0
    set.frees.should eq 1
  end
end
