require "spec"
require "../../src/termutil"

describe TermUtil::PointerShape do
  it "round-trips CSS names" do
    TermUtil::PointerShape.values.each do |shape|
      TermUtil::PointerShape.parse_css?(shape.css).should eq shape
    end
    TermUtil::PointerShape::ColResize.css.should eq "col-resize"
    TermUtil::PointerShape.parse_css?("nope").should be_nil
  end

  it "falls back to supported shapes" do
    supported = Set{TermUtil::PointerShape::Pointer, TermUtil::PointerShape::Default}
    TermUtil::PointerShape::Grabbing.resolve(supported).should eq TermUtil::PointerShape::Pointer
    TermUtil::PointerShape::ColResize.resolve(supported).should eq TermUtil::PointerShape::Default
    TermUtil::PointerShape::Text.resolve(Set(TermUtil::PointerShape).new).should be_nil
  end
end
