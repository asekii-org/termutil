require "./spec_helper"
require "base64"

# A PNG of *w* x *h* pixels of one color, base64.
private def png(w, h, color : UInt8 = 0xff_u8) : String
  Base64.strict_encode(TermUtil::PNG.encode(Bytes.new(w * h * 4, color), w, h))
end

# A 20 x 10 terminal with 10 x 20 pixel cells.
private def iterm_term : TermUtil::Terminal
  t = term(20, 10)
  t.cell_pixels = {10, 20}
  t
end

# The OSC 1337 `File=` sequence for *data* with *args*.
private def file(args : String, data : String) : String
  "\e]1337;File=#{args}:#{data}\a"
end

describe TermUtil::Terminal do
  describe "iTerm2 inline images" do
    it "shows a PNG at the cursor and moves past it" do
      t = iterm_term
      t.feed("ab")
      t.feed(file("name=eA==;size=100;inline=1", png(20, 40)))
      p = t.placements.first
      {p.cols, p.rows, p.contain?}.should eq({2, 2, true})
      {p.image.width, p.image.height}.should eq({20, 40})
      t.placement_cell(p).should eq({0, 2})
      t.cursor.should eq({4, 1})
    end

    it "shows nothing without inline=1" do
      t = iterm_term
      t.feed(file("size=10", png(2, 2)))
      t.feed(file("inline=0", png(2, 2)))
      t.placements.should be_empty
      t.graphics.images.should be_empty
    end

    it "sizes in cells, pixels and percents" do
      t = iterm_term
      t.feed(file("inline=1;width=4", png(20, 40)))
      t.placements.last.cols.should eq 4
      t.placements.last.rows.should eq 4
      t.feed(file("inline=1;height=100px", png(20, 40)))
      {t.placements.last.cols, t.placements.last.rows}.should eq({5, 5})
      t.feed(file("inline=1;width=50%;height=2;preserveAspectRatio=0", png(20, 40)))
      p = t.placements.last
      {p.cols, p.rows, p.contain?}.should eq({10, 2, false})
      t.feed(file("inline=1;width=auto;height=auto", png(20, 40)))
      {t.placements.last.cols, t.placements.last.rows}.should eq({2, 2})
    end

    it "narrows images wider than the screen" do
      t = iterm_term
      t.feed(file("inline=1", png(400, 40)))
      {t.placements.last.cols, t.placements.last.rows}.should eq({20, 1})
    end

    it "leaves the cursor with doNotMoveCursor=1" do
      t = iterm_term
      t.feed("ab")
      t.feed(file("inline=1;doNotMoveCursor=1", png(20, 40)))
      t.placements.size.should eq 1
      t.cursor.should eq({2, 0})
    end

    it "collects a file sent in parts" do
      t = iterm_term
      data = png(20, 40)
      t.feed("\e]1337;MultipartFile=inline=1;size=#{data.size}\a")
      t.feed("\e]1337;FilePart=#{data[0, 12]}\a")
      t.placements.should be_empty
      t.feed("\e]1337;FilePart=#{data[12..]}\a")
      t.feed("\e]1337;FileEnd\a")
      t.placements.size.should eq 1
      t.feed("\e]1337;FilePart=#{data}\a\e]1337;FileEnd\a")
      t.placements.size.should eq 1
    end

    it "takes files past the OSC limit" do
      t = iterm_term
      pixels = Random.new(1).random_bytes(600 * 600 * 4)
      data = Base64.strict_encode(TermUtil::PNG.encode(pixels, 600, 600))
      data.bytesize.should be > TermUtil::VT::Parser::OSC_LIMIT
      t.feed(file("inline=1", data))
      t.placements.first.image.width.should eq 600
    end

    it "drops what it cannot decode" do
      t = iterm_term
      t.feed(file("inline=1", Base64.strict_encode("GIF89a not really")))
      t.feed(file("inline=1", "!!!"))
      t.placements.should be_empty
    end

    it "decodes other formats with the image decoder and plays them" do
      t = iterm_term
      before = TermUtil::Terminal.image_decoder
      red = Bytes.new(2 * 2 * 4) { |i| i % 4 == 1 || i % 4 == 2 ? 0_u8 : 255_u8 }
      green = Bytes.new(2 * 2 * 4) { |i| i % 4 == 0 || i % 4 == 2 ? 0_u8 : 255_u8 }
      TermUtil::Terminal.image_decoder = ->(data : Bytes) do
        String.new(data) == "GIF" ? TermUtil::Terminal::DecodedImage.new(2, 2, [red, green], [100, 50]) : nil
      end
      t.feed(file("inline=1", Base64.strict_encode("GIF")))
      img = t.placements.first.image
      img.frames.size.should eq 2
      img.gaps.should eq [100, 50]
      img.playing?.should be_true
      t.graphics.animate(0.0).should eq 100.0
      t.graphics.animate(100.0).should eq 50.0
      img.pixels.should eq green
    ensure
      TermUtil::Terminal.image_decoder = before
    end

    it "drops decoded images whose frames do not match their size" do
      t = iterm_term
      before = TermUtil::Terminal.image_decoder
      TermUtil::Terminal.image_decoder = ->(data : Bytes) do
        TermUtil::Terminal::DecodedImage.new(2, 2, [Bytes.new(3)], [0]).as(TermUtil::Terminal::DecodedImage?)
      end
      t.feed(file("inline=1", Base64.strict_encode("GIF")))
      t.placements.should be_empty
    ensure
      TermUtil::Terminal.image_decoder = before
    end
  end
end
