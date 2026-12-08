require "spec"
require "../../src/termutil"

private alias G = TermUtil::Glyphs

private def vg(payload : String, vb : String? = "0,0,10,10", fit : String? = nil, align : String? = nil) : G::Vector
  G::Vector.parse(payload.to_slice, vb, fit, align)
end

private def reason(payload : String, vb : String? = "0,0,10,10", fit : String? = nil, align : String? = nil) : G::Reason?
  vg(payload, vb, fit, align)
  nil
rescue e : G::Error
  e.reason
end

describe G::Vector do
  it "parses fills, strokes and clips" do
    v = vg("clip=1,evenodd:M0 0H10V10z|fill=nonzero,fg:M0 0L10 0 10 10z|stroke=1/butt/miter2,#ff000080:M2 2L8 8")
    v.layers.map(&.kind).should eq [G::Layer::Kind::Clip, G::Layer::Kind::Fill, G::Layer::Kind::Stroke]
    v.layers[0].clips.should eq 1
    v.layers[0].rule.should eq G::Rule::EvenOdd
    s = v.layers[2]
    s.width.should eq 1.0
    s.cap.should eq G::Cap::Butt
    s.join.should eq G::Join::Miter
    s.miter_limit.should eq 2.0
    s.paint.should eq G::Color.new(false, 1_f32, 0_f32, 0_f32, 128 / 255_f32)
    v.foreground?.should be_false
    v.uses_foreground?.should be_true
  end

  it "defaults stroke styles to round" do
    l = vg("stroke=0.5,fg:M0 0L1 1").layers[0]
    l.cap.should eq G::Cap::Round
    l.join.should eq G::Join::Round
    l.miter_limit.should eq 4.0
  end

  it "parses foreground alpha" do
    v = vg("fill=nonzero,fg@0.25:M0 0L1 1z")
    v.layers[0].paint.should eq G::Color.new(true, 1_f32, 1_f32, 1_f32, 0.25_f32)
    v.foreground?.should be_true
  end

  it "parses gradients" do
    v = vg("fill=nonzero,lin(0 0 10 0 reflect m 1 0 0 1 2 3/0 #000000/1 fg@0.5):M0 0H10V10z")
    g = v.layers[0].paint.as(G::Gradient)
    g.radial?.should be_false
    g.spread.should eq G::Spread::Reflect
    g.matrix.e.should eq 2.0
    g.stops.size.should eq 2
    g.stops[1].color.fg.should be_true
    r = vg("fill=nonzero,rad(5 5 0 5 5 5/0 #ffffff/0.5 #00000000/1 #ff0000):M0 0H10V10z").layers[0].paint.as(G::Gradient)
    r.radial?.should be_true
    r.coords.to_a.should eq [5.0, 5.0, 0.0, 5.0, 5.0, 5.0]
    r.stops.size.should eq 3
  end

  it "resolves relative commands, smooth curves and closes" do
    p = vg("fill=nonzero,fg:m1 1 l2 0 h1 v1 z l1 1").layers[0].path
    p.ops.should eq [G::Path::Op::Move, G::Path::Op::Line, G::Path::Op::Line, G::Path::Op::Line, G::Path::Op::Close,
                     G::Path::Op::Move, G::Path::Op::Line]
    p.points.should eq [1.0, 1.0, 3.0, 1.0, 4.0, 1.0, 4.0, 2.0, 1.0, 1.0, 2.0, 2.0]
    c = vg("fill=nonzero,fg:M0 0C1 0 2 1 2 2S3 4 4 4").layers[0].path
    c.points[-6, 2].should eq [2.0, 3.0]
    q = vg("fill=nonzero,fg:M0 0Q1 0 2 2T4 4").layers[0].path
    q.points[-4, 2].should eq [3.0, 4.0]
  end

  it "turns arcs into cubics" do
    p = vg("fill=nonzero,fg:M0 5A5 5 0 1 1 10 5A5 5 0 1 1 0 5z").layers[0].path
    p.ops.count(&.cubic?).should eq 4
    p.points[12, 2].should eq [10.0, 5.0]
    p.points[6, 2].map(&.round(9)).should eq [5.0, 0.0]
    vg("fill=nonzero,fg:M0 0A0 5 0 0 1 4 4").layers[0].path.ops[1].should eq G::Path::Op::Line
  end

  it "places the viewBox" do
    v = vg("fill=nonzero,fg:M0 0L1 1z", "0 0 10 20")
    v.placement(20.0, 20.0).should eq G::Matrix.new(1.0, 0.0, 0.0, 1.0, 5.0, 0.0)
    v = vg("fill=nonzero,fg:M0 0L1 1z", "0,0,10,20", "cover", "start,end")
    v.placement(20.0, 20.0).should eq G::Matrix.new(2.0, 0.0, 0.0, 2.0, 0.0, -20.0)
    v = vg("fill=nonzero,fg:M0 0L1 1z", "5,5,10,20", "stretch")
    v.placement(20.0, 20.0).should eq G::Matrix.new(2.0, 0.0, 0.0, 1.0, -10.0, -5.0)
  end

  it "rejects malformed payloads" do
    ["", "fill=nonzero,fg:", "fill=nonzero,fg:L1 1", "fill=nonzero,fg:M0 0|", "fill=odd,fg:M0 0",
     "fill=nonzero,#fff:M0 0", "fill=nonzero,fg@2:M0 0", "stroke=0,fg:M0 0", "stroke=1/miter0.5,fg:M0 0",
     "stroke=1/butt/square,fg:M0 0", "stroke=20,fg:M0 0", "fill=nonzero,fg:M1. 0", "fill=nonzero,fg:M0 0,",
     "fill=nonzero,lin(0 0 1 0/0 fg):M0 0", "fill=nonzero,lin(0 0 1 0/0.5 fg/0.2 fg):M0 0",
     "fill=nonzero,rad(0 0 -1 0 0 1/0 fg/1 fg):M0 0", "fill=nonzero,fg,m 0 0 0 0 0 0:M0 0",
     "clip=1,nonzero:M0 0", "clip=1,nonzero:M0 0|clip=1,nonzero:M0 0|fill=nonzero,fg:M0 0",
     "fill=nonzero,fg:M0 0A1 1 0 2 0 1 1", "fill=nonzero,fg:M0 0\tL1 1"].each do |p|
      reason(p).should eq G::Reason::MalformedPayload
    end
    reason("fill=nonzero,fg:M0 0", nil).should eq G::Reason::MalformedPayload
    reason("fill=nonzero,fg:M0 0", "0,0,0,1").should eq G::Reason::MalformedPayload
    reason("fill=nonzero,fg:M0 0", "0,0,1,5000").should eq G::Reason::MalformedPayload
    reason("fill=nonzero,fg:M0 0", fit: "fill").should eq G::Reason::MalformedPayload
    reason("fill=nonzero,fg:M0 0", align: "start,baseline").should eq G::Reason::MalformedPayload
  end

  it "reports limits" do
    reason("fill=nonzero,fg:M0 0" + " " * G::Vector::MAX_PAYLOAD).should eq G::Reason::PayloadTooLarge
    reason("fill=nonzero,fg:M0 1e39").should eq G::Reason::OutlineTooLarge
    reason("fill=nonzero,fg:M0 0L100 0").should eq G::Reason::OutlineTooLarge
    reason("fill=nonzero,fg:M0 0" + "L1 1L0 0" * 1100).should eq G::Reason::OutlineTooLarge
    reason((["fill=nonzero,fg:M0 0"] * 129).join('|')).should eq G::Reason::OutlineTooLarge
    reason("fill=nonzero,fg:M0 1e39", nil).should eq G::Reason::MalformedPayload
  end

  it "gives each glyph its own serial" do
    vg("fill=nonzero,fg:M0 0").serial.should_not eq vg("fill=nonzero,fg:M0 0").serial
  end
end

describe G::Matrix do
  it "composes and inverts" do
    m = G::Matrix.new(2.0, 0.0, 0.0, 3.0, 1.0, 1.0)
    m.then(G::Matrix.new(1.0, 0.0, 0.0, 1.0, 5.0, 0.0)).apply(1.0, 1.0).should eq({8.0, 4.0})
    i = m.invert.not_nil!
    i.apply(*m.apply(4.0, 7.0)).should eq({4.0, 7.0})
    m.singular_values.should eq({2.0, 3.0})
    G::Matrix.new(0.0, 0.0, 0.0, 0.0, 0.0, 0.0).invert.should be_nil
  end
end
