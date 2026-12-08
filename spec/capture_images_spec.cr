require "./spec_helper"
require "base64"

# Base64 RGB pixels of *w* x *h*, every byte *value*.
private def rgb(w, h, value = 0x80) : String
  Base64.strict_encode(Bytes.new(w * h * 3, value.to_u8))
end

# A copy of *t* made from its capture with images.
private def copy(t : TermUtil::Terminal) : TermUtil::Terminal
  c = TermUtil::Terminal.new(t.cols, t.rows)
  c.cell_pixels = t.cell_pixels
  c.feed(t.capture(:vt, true, true, images: true))
  c
end

# What a placement looks like: anchor, size, crop, offset, layer, fit and
# pixels.
private def shape(t : TermUtil::Terminal, p : TermUtil::Terminal::Placement)
  {t.placement_cell(p), p.cols, p.rows, p.source, p.offset, p.z, p.contain?, p.image.pixels}
end

describe TermUtil::Terminal do
  describe "#capture with images" do
    it "recreates kitty images and placements without moving the cursor" do
      t = term(20, 6)
      t.feed("ab")
      t.feed("\e_Ga=T,f=24,s=4,v=2,i=7,I=3,p=2,c=3,r=1,x=1,w=2,X=2,z=-1;#{rgb(4, 2)}\e\\")
      t.feed("cd")
      c = copy(t)
      c.placements.map { |p| shape(c, p) }.should eq(t.placements.map { |p| shape(t, p) })
      c.placements.first.id.should eq(2)
      c.graphics.images[7].number.should eq(3)
      lines(c).should eq(lines(t))
      c.cursor.should eq(t.cursor)
      c.take_output.should be_empty
    end

    it "keeps images that are stored but not placed, and virtual placements" do
      t = term(20, 6)
      t.feed("\e_Ga=t,f=24,s=2,v=2,i=1;#{rgb(2, 2)}\e\\")
      t.feed("\e_Ga=t,f=24,s=2,v=2,i=2;#{rgb(2, 2, 0x10)}\e\\")
      t.feed("\e_Ga=p,U=1,i=2,c=4,r=2\e\\")
      c = copy(t)
      c.graphics.images.keys.sort.should eq([1_u32, 2_u32])
      c.graphics.images[2].pixels.should eq(t.graphics.images[2].pixels)
      c.graphics.virtual.map { |v| {v.image.id, v.cols, v.rows} }.should eq([{2_u32, 4, 2}])
    end

    it "recreates placements that scrolled into the history" do
      t = term(20, 4)
      t.feed("\e_Ga=T,f=24,s=2,v=2,i=1,c=2,r=1;#{rgb(2, 2)}\e\\")
      t.feed("\r\n" * 6 + "end")
      c = copy(t)
      t.placement_cell(t.placements.first).should eq({-3, 0})
      c.graphics.placements.map { |p| {p.cols, p.rows, c.placement_cell(p)} }
        .should eq(t.graphics.placements.map { |p| {p.cols, p.rows, t.placement_cell(p)} })
    end

    it "recreates the frames and the state of an animation" do
      t = term(20, 6)
      t.feed("\e_Ga=T,f=24,s=2,v=2,i=1,c=2,r=1;#{rgb(2, 2, 1)}\e\\")
      t.feed("\e_Ga=f,f=24,s=2,v=2,i=1,z=100;#{rgb(2, 2, 2)}\e\\")
      t.feed("\e_Ga=f,f=24,s=2,v=2,i=1,z=-1;#{rgb(2, 2, 3)}\e\\")
      t.feed("\e_Ga=a,i=1,r=1,z=30\e\\")
      t.feed("\e_Ga=a,i=1,c=2,s=2,v=4\e\\")
      t.take_output
      a = t.graphics.images[1]
      b = copy(t).graphics.images[1]
      b.frames.should eq(a.frames)
      b.gaps.should eq([30, 100, 0])
      {b.current, b.animation, b.loops}.should eq({1, TermUtil::Terminal::Image::Animation::Loading, 3})
    end

    it "recreates sixel images outside the id table" do
      t = term(20, 6)
      t.cell_pixels = {2, 6}
      t.feed("\ePq#0;2;100;0;0#0~~\e\\x")
      c = copy(t)
      c.placements.map { |p| shape(c, p) }.should eq(t.placements.map { |p| shape(t, p) })
      c.placements.first.image.id.should eq(0)
      c.graphics.images.size.should eq(0)
      lines(c).should eq(lines(t))
    end

    it "recreates iTerm2 images that keep their aspect ratio" do
      t = term(20, 6)
      t.cell_pixels = {10, 20}
      png = Base64.strict_encode(TermUtil::PNG.encode(Bytes.new(20 * 40 * 4, 0xff_u8), 20, 40))
      t.feed("\e]1337;File=inline=1;width=4;height=2:#{png}\a")
      c = copy(t)
      c.placements.map { |p| shape(c, p) }.should eq(t.placements.map { |p| shape(t, p) })
      c.placements.first.contain?.should be_true
    end

    it "recreates images on the alternate screen" do
      t = term(20, 6)
      t.feed("\e[?1049h\e[3;4H")
      t.feed("\e_Ga=T,f=24,s=2,v=2,i=1,c=2,r=1;#{rgb(2, 2)}\e\\")
      c = copy(t)
      c.placements.map { |p| shape(c, p) }.should eq(t.placements.map { |p| shape(t, p) })
    end

    it "leaves the images out unless asked" do
      t = term(20, 6)
      t.feed("\e_Ga=T,f=24,s=2,v=2,i=1,c=2,r=1;#{rgb(2, 2)}\e\\")
      t.capture(:vt, true, true).should_not contain("\e_G")
    end
  end

  describe "#capture of prompts" do
    it "keeps how the shell takes clicks in its prompt" do
      t = term(20, 4)
      t.feed("\e]133;A;click_events=1\e\\$ ")
      c = TermUtil::Terminal.new(20, 4)
      c.feed(t.capture(:vt, true, true))
      t.take_output
      t.click_prompt(5, 0).should be_true
      c.click_prompt(5, 0).should be_true
      c.take_output.should eq(t.take_output)
    end
  end
end
