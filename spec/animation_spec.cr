require "./spec_helper"
require "base64"

# *w* x *h* pixels of one RGBA color, base64 for a kitty `f=32` payload.
private def rgba(w, h, color : {Int32, Int32, Int32, Int32}) : String
  px = Bytes.new(w * h * 4)
  (w * h).times do |i|
    px[i * 4] = color[0].to_u8
    px[i * 4 + 1] = color[1].to_u8
    px[i * 4 + 2] = color[2].to_u8
    px[i * 4 + 3] = color[3].to_u8
  end
  Base64.strict_encode(px)
end

private RED   = {255, 0, 0, 255}
private GREEN = {0, 255, 0, 255}
private BLUE  = {0, 0, 255, 255}
private CLEAR = {0, 0, 0, 0}

# The RGBA pixel at *x*, *y* of frame *frame* of *image*.
private def pixel(image : TermUtil::Terminal::Image, frame : Int32, x : Int32, y : Int32) : {Int32, Int32, Int32, Int32}
  px = image.frames[frame]
  i = (y * image.width + x) * 4
  {px[i].to_i, px[i + 1].to_i, px[i + 2].to_i, px[i + 3].to_i}
end

# A terminal with a 2x2 red image, id 1, placed when *place*.
private def animated(place = false) : {TermUtil::Terminal, TermUtil::Terminal::Image}
  t = term(20, 10)
  t.cell_pixels = {10, 20}
  t.feed("\e_Ga=#{place ? 'T' : 't'},f=32,s=2,v=2,i=1,q=2;#{rgba(2, 2, RED)}\e\\")
  {t, t.graphics.images[1]}
end

describe TermUtil::Terminal do
  describe "kitty animation" do
    it "adds frames and answers with their number" do
      t, img = animated
      reply(t, "\e_Ga=f,i=1,f=32,s=2,v=2;#{rgba(2, 2, GREEN)}\e\\").should eq "\e_Gi=1,r=2;OK\e\\"
      reply(t, "\e_Ga=f,i=1,f=32,s=2,v=2,z=-1;#{rgba(2, 2, BLUE)}\e\\").should eq "\e_Gi=1,r=3;OK\e\\"
      img.frames.size.should eq 3
      img.gaps.should eq [0, 40, 0]
      pixel(img, 1, 1, 1).should eq GREEN
      img.pixels.should be img.frames[0]
    end

    it "takes chunked frame data" do
      t, img = animated
      data = rgba(2, 2, GREEN)
      reply(t, "\e_Ga=f,i=1,f=32,s=2,v=2,m=1;#{data[0, 8]}\e\\\e_Gm=0;#{data[8..]}\e\\").should eq "\e_Gi=1,r=2;OK\e\\"
      pixel(img, 1, 0, 0).should eq GREEN
    end

    it "draws partial frames over a frame or a color" do
      t, img = animated
      t.feed("\e_Ga=f,i=1,f=32,s=1,v=1,x=1,y=1,c=1;#{rgba(1, 1, BLUE)}\e\\")
      pixel(img, 1, 0, 0).should eq RED
      pixel(img, 1, 1, 1).should eq BLUE
      t.feed("\e_Ga=f,i=1,f=32,s=1,v=1,Y=65535;#{rgba(1, 1, CLEAR)}\e\\")
      pixel(img, 2, 0, 0).should eq BLUE
      pixel(img, 2, 1, 1).should eq BLUE
      t.feed("\e_Ga=f,i=1,f=32,s=1,v=1;#{rgba(1, 1, GREEN)}\e\\")
      pixel(img, 3, 0, 0).should eq GREEN
      pixel(img, 3, 1, 0).should eq CLEAR
    end

    it "blends unless X=1 replaces" do
      t, img = animated
      t.feed("\e_Ga=f,i=1,f=32,s=1,v=1,c=1;#{rgba(1, 1, {0, 0, 255, 128})}\e\\")
      r, _, b, a = pixel(img, 1, 0, 0)
      {r > 100, b > 100, a}.should eq({true, true, 255})
      t.feed("\e_Ga=f,i=1,f=32,s=1,v=1,c=1,X=1;#{rgba(1, 1, CLEAR)}\e\\")
      pixel(img, 2, 0, 0).should eq CLEAR
    end

    it "edits a frame with r" do
      t, img = animated
      version = img.version
      reply(t, "\e_Ga=f,i=1,r=1,f=32,s=1,v=1,x=1,X=1;#{rgba(1, 1, GREEN)}\e\\").should eq "\e_Gi=1,r=1;OK\e\\"
      img.frames.size.should eq 1
      pixel(img, 0, 1, 0).should eq GREEN
      pixel(img, 0, 0, 0).should eq RED
      img.version.should_not eq version
    end

    it "answers errors" do
      t, _ = animated
      reply(t, "\e_Ga=f,i=9,f=32,s=1,v=1;#{rgba(1, 1, RED)}\e\\").should start_with "\e_Gi=9;ENOENT"
      reply(t, "\e_Ga=f,i=1,f=32,s=3,v=3;#{rgba(3, 3, RED)}\e\\").should start_with "\e_Gi=1;EINVAL"
      reply(t, "\e_Ga=f,i=1,c=5,f=32,s=1,v=1;#{rgba(1, 1, RED)}\e\\").should start_with "\e_Gi=1;ENOENT"
    end

    it "plays, loops and stops" do
      t, img = animated(place: true)
      t.feed("\e_Ga=f,i=1,f=32,s=2,v=2,z=100,q=2;#{rgba(2, 2, GREEN)}\e\\")
      t.feed("\e_Ga=f,i=1,f=32,s=2,v=2,z=100,q=2;#{rgba(2, 2, BLUE)}\e\\")
      t.graphics.animate(0.0).should be_nil
      t.feed("\e_Ga=a,i=1,s=3,v=2\e\\")
      img.playing?.should be_true
      t.graphics.animate(0.0).should eq 100.0
      img.current.should eq 1
      t.graphics.animate(50.0).should eq 50.0
      img.current.should eq 1
      t.graphics.animate(100.0).should eq 100.0
      img.current.should eq 2
      t.graphics.animate(200.0).should be_nil
      img.current.should eq 2
      img.playing?.should be_false
    end

    it "loops without end and waits for frames while loading" do
      t, img = animated(place: true)
      t.feed("\e_Ga=f,i=1,f=32,s=2,v=2,z=100,q=2;#{rgba(2, 2, GREEN)}\e\\")
      t.feed("\e_Ga=a,i=1,s=3,v=1\e\\")
      t.graphics.animate(0.0)
      t.graphics.animate(100.0).should eq 100.0
      img.current.should eq 1
      t.feed("\e_Ga=a,i=1,s=2\e\\")
      t.graphics.animate(200.0).should be_nil
      img.current.should eq 1
      t.feed("\e_Ga=f,i=1,f=32,s=2,v=2,z=100,q=2;#{rgba(2, 2, BLUE)}\e\\")
      t.graphics.animate(200.0).should eq 100.0
      img.current.should eq 2
    end

    it "plays only placed images" do
      t, img = animated
      t.feed("\e_Ga=f,i=1,f=32,s=2,v=2,z=100,q=2;#{rgba(2, 2, GREEN)}\e\\")
      t.feed("\e_Ga=a,i=1,s=3\e\\")
      t.graphics.animate(0.0).should be_nil
      img.current.should eq 0
    end

    it "shows a frame and sets gaps" do
      t, img = animated
      t.feed("\e_Ga=f,i=1,f=32,s=2,v=2,q=2;#{rgba(2, 2, GREEN)}\e\\")
      t.feed("\e_Ga=a,i=1,c=2,r=2,z=250\e\\")
      img.current.should eq 1
      img.gaps[1].should eq 250
      pixel(img, 1, 0, 0).should eq GREEN
      img.pixels.should be img.frames[1]
    end

    it "composes a rectangle of one frame onto another" do
      t, img = animated
      t.feed("\e_Ga=f,i=1,f=32,s=2,v=2,q=2;#{rgba(2, 2, GREEN)}\e\\")
      reply(t, "\e_Ga=c,i=1,r=2,c=1,w=1,h=1,x=1,y=1\e\\").should eq "\e_Gi=1;OK\e\\"
      pixel(img, 0, 1, 1).should eq GREEN
      pixel(img, 0, 0, 0).should eq RED
      reply(t, "\e_Ga=c,i=1,r=5,c=1\e\\").should start_with "\e_Gi=1;ENOENT"
      reply(t, "\e_Ga=c,i=1,r=2,c=1,w=2,h=2,x=1\e\\").should start_with "\e_Gi=1;EINVAL"
      reply(t, "\e_Ga=c,i=1,r=1,c=1,w=2,h=1,x=1\e\\").should start_with "\e_Gi=1;EINVAL"
    end

    it "deletes frames" do
      t, img = animated(place: true)
      t.feed("\e_Ga=f,i=1,f=32,s=2,v=2,q=2;#{rgba(2, 2, GREEN)}\e\\")
      t.feed("\e_Ga=f,i=1,f=32,s=2,v=2,q=2;#{rgba(2, 2, BLUE)}\e\\")
      t.feed("\e_Ga=a,i=1,c=3\e\\")
      t.feed("\e_Ga=d,d=f,i=1,r=2\e\\")
      img.frames.size.should eq 2
      img.current.should eq 1
      pixel(img, 1, 0, 0).should eq BLUE
      t.feed("\e_Ga=d,d=f,i=1,r=9\e\\")
      img.frames.size.should eq 1
      img.current.should eq 0
      t.feed("\e_Ga=d,d=f,i=1\e\\")
      t.graphics.images[1]?.should_not be_nil
      t.feed("\e_Ga=d,d=F,i=1\e\\")
      t.graphics.images[1]?.should be_nil
    end

    it "answers feature queries" do
      t = term
      reply(t, "\e_Ga=q,i=31,e=f,r=1,X=1\e\\").should eq "\e_Gi=31,e=f,r=1,X=1;OK\e\\"
      reply(t, "\e_Ga=q,i=31,e=T,U=1,C=1\e\\").should eq "\e_Gi=31,e=T,C=1,U=1;OK\e\\"
      reply(t, "\e_Ga=q,i=31,e=a,s=3,v=1\e\\").should eq "\e_Gi=31,e=a,s=3,v=1;OK\e\\"
      reply(t, "\e_Ga=q,i=31,e=c,C=1\e\\").should eq "\e_Gi=31,e=c,C=1;OK\e\\"
      reply(t, "\e_Ga=q,i=31,e=T,C=2\e\\").should eq "\e_Gi=31,e=T;OK\e\\"
      reply(t, "\e_Ga=q,i=31,e=Z\e\\").should eq "\e_Gi=31;OK\e\\"
      reply(t, "\e_Ga=q,i=31,e=f,q=1\e\\").should eq ""
    end
  end
end
