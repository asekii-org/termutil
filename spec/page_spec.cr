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

  it "compresses old pages and reads them back" do
    list = T::PageList.new(10, 2, 10_000)
    first = list[0]
    first.page.write(first.row, 3, T::Packed.new('q'.ord.to_u32, 0_u16))
    (T::Page.capacity_for(10) * 5).times { list.scroll_up(T::Packed::EMPTY) }
    first.page.frozen?.should be_true
    first[3].rune.should eq 'q'.ord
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
