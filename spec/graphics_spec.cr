require "./spec_helper"
require "base64"

private def rgb(w, h) : String
  Base64.strict_encode(Bytes.new(w * h * 3, 0x80_u8))
end

describe TermUtil::Terminal do
  describe "kitty graphics" do
    it "transmits, places and answers" do
      t = term(20, 10)
      t.cell_pixels = {10, 20}
      reply(t, "\e_Ga=T,f=24,s=30,v=40,i=5;#{rgb(30, 40)}\e\\").should eq "\e_Gi=5;OK\e\\"
      p = t.placements.first
      {p.cols, p.rows, p.image.width}.should eq({3, 2, 30})
      t.cursor.should eq({3, 1})
    end

    it "takes chunked data and keeps quiet when asked" do
      t = term(20, 10)
      data = rgb(4, 4)
      reply(t, "\e_Ga=t,f=24,s=4,v=4,i=2,m=1;#{data[0, 32]}\e\\\e_Gm=0;#{data[32..]}\e\\").should eq "\e_Gi=2;OK\e\\"
      t.graphics.images[2].width.should eq 4
      reply(t, "\e_Ga=p,i=2,q=1,c=5,r=2\e\\").should eq ""
      t.placements.first.cols.should eq 5
    end

    it "answers queries and errors" do
      t = term
      reply(t, "\e_Ga=q,i=31,f=24,s=1,v=1;#{rgb(1, 1)}\e\\").should eq "\e_Gi=31;OK\e\\"
      t.graphics.images.empty?.should be_true
      reply(t, "\e_Ga=p,i=99\e\\").should start_with "\e_Gi=99;ENOENT"
      reply(t, "\e_Ga=T,f=24,i=3;AAAA\e\\").should start_with "\e_Gi=3;EINVAL"
    end

    it "decodes PNG and zlib data" do
      t = term
      png = TermUtil::PNG.encode(Bytes.new(2 * 2 * 4, 0xff_u8), 2, 2)
      reply(t, "\e_Ga=t,f=100,i=4;#{Base64.strict_encode(png)}\e\\").should eq "\e_Gi=4;OK\e\\"
      io = IO::Memory.new
      Compress::Zlib::Writer.open(io) { |z| z.write(Bytes.new(3, 9_u8)) }
      reply(t, "\e_Ga=t,f=24,s=1,v=1,o=z,i=6;#{Base64.strict_encode(io.to_slice)}\e\\").should eq "\e_Gi=6;OK\e\\"
      t.graphics.images[6].pixels.should eq Bytes[9, 9, 9, 255]
    end

    it "deletes placements and images" do
      t = term(20, 10)
      t.feed("\e_Ga=T,f=24,s=1,v=1,i=1,q=2;#{rgb(1, 1)}\e\\\e_Ga=T,f=24,s=1,v=1,i=2,q=2;#{rgb(1, 1)}\e\\")
      t.placements.size.should eq 2
      t.feed("\e_Ga=d,d=i,i=1\e\\")
      t.placements.size.should eq 1
      t.graphics.images.has_key?(1).should be_true
      t.feed("\e_Ga=d,d=A\e\\")
      t.placements.empty?.should be_true
      t.graphics.images.has_key?(2).should be_false
    end

    it "drops images when the screen clears" do
      t = term
      t.feed("\e_Ga=T,f=24,s=1,v=1,i=1,q=2;#{rgb(1, 1)}\e\\\e[2J")
      t.placements.empty?.should be_true
    end
  end

  describe "sixel" do
    it "decodes an image and moves the cursor below it" do
      t = term(20, 10)
      t.cell_pixels = {10, 20}
      t.feed("ab\eP0;1;0q\"1;1;20;18#1;2;100;0;0#1!20~-!20~-!20~\e\\")
      p = t.placements.first
      {p.image.width, p.image.height, p.cols, p.rows}.should eq({20, 18, 2, 1})
      p.image.pixels[0, 4].should eq Bytes[255, 0, 0, 255]
      t.cursor.should eq({2, 1})
    end

    it "reports graphics limits" do
      t = term(10, 5)
      t.cell_pixels = {10, 20}
      reply(t, "\e[?1;1S").should eq "\e[?1;0;1024S"
      reply(t, "\e[?2;1S").should eq "\e[?2;0;100;100S"
      reply(t, "\e[16t").should eq "\e[6;20;10t"
    end
  end
end
