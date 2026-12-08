require "./lz4_helper"

describe TermUtil::LZ4 do
  it "computes compress_bound" do
    TermUtil::LZ4.compress_bound(0).should eq(16)
    TermUtil::LZ4.compress_bound(255).should eq(272)
    expect_raises(TermUtil::LZ4::InputTooLarge) { TermUtil::LZ4.compress_bound(TermUtil::LZ4::MAX_INPUT_SIZE + 1) }
  end

  it "decodes literal-only compatibility vectors" do
    TermUtil::LZ4.decompress(Bytes[0], Bytes.empty).should eq(0)

    hello = Bytes.new(5)
    TermUtil::LZ4.decompress(Bytes[0x50, 'h'.ord, 'e'.ord, 'l'.ord, 'l'.ord, 'o'.ord], hello).should eq(5)
    String.new(hello).should eq("hello")

    encoded = Bytes.new(17, 'x'.ord.to_u8)
    encoded[0] = 0xF0
    encoded[1] = 0
    fifteen = Bytes.new(15)
    TermUtil::LZ4.decompress(encoded, fifteen)
    fifteen.all?('x'.ord).should be_true
  end

  it "decodes an overlapping match" do
    output = Bytes.new(5)
    TermUtil::LZ4.decompress(Bytes[0x10, 'a'.ord, 0x01, 0x00], output).should eq(5)
    String.new(output).should eq("aaaaa")
  end

  it "decodes an extended overlapping match" do
    output = Bytes.new(275)
    TermUtil::LZ4.decompress(Bytes[0x1F, 'a'.ord, 0x01, 0x00, 0xFF, 0x00], output).should eq(275)
    output.all?('a'.ord).should be_true
  end

  it "decodes short offsets" do
    output = Bytes.new(6)
    TermUtil::LZ4.decompress(Bytes[0x20, 'a'.ord, 'b'.ord, 0x02, 0x00], output)
    String.new(output).should eq("ababab")

    output = Bytes.new(9)
    TermUtil::LZ4.decompress(Bytes[0x32, 'a'.ord, 'b'.ord, 'c'.ord, 0x03, 0x00], output)
    String.new(output).should eq("abcabcabc")

    output = Bytes.new(8)
    TermUtil::LZ4.decompress(Bytes[0x40, 'a'.ord, 'b'.ord, 'c'.ord, 'd'.ord, 0x04, 0x00], output)
    String.new(output).should eq("abcdabcd")
  end

  it "overwrites bounded wild copies with final literals" do
    output = Bytes.new(15)
    TermUtil::LZ4.decompress(Bytes[0x15, 'a'.ord, 0x01, 0x00, 0x50, '1'.ord, '2'.ord, '3'.ord, '4'.ord, '5'.ord], output)
    String.new(output).should eq("aaaaaaaaaa12345")

    output = Bytes.new(22)
    TermUtil::LZ4.decompress(Bytes[0x85, 'a'.ord, 'b'.ord, 'c'.ord, 'd'.ord, 'e'.ord, 'f'.ord, 'g'.ord, 'h'.ord,
      0x08, 0x00, 0x50, '1'.ord, '2'.ord, '3'.ord, '4'.ord, '5'.ord], output)
    String.new(output).should eq("abcdefghabcdefgha12345")
  end

  it "decodes the maximum match offset" do
    literal_len = UInt16::MAX.to_i32
    extension_len = (literal_len - 15) // 255 + 1
    encoded = Bytes.new(1 + extension_len + literal_len + 2)
    op = 0
    encoded[op] = 0xF0
    op += 1
    rest = literal_len - 15
    while rest >= 255
      encoded[op] = 255
      op += 1
      rest -= 255
    end
    encoded[op] = rest.to_u8
    op += 1
    literal_len.times { |i| encoded[op + i] = i.to_u8! }
    op += literal_len
    encoded[op] = 0xFF
    encoded[op + 1] = 0xFF
    op += 2
    op.should eq(encoded.size)

    output = Bytes.new(literal_len + 4)
    TermUtil::LZ4.decompress(encoded, output).should eq(output.size)
    output[literal_len..].should eq(encoded[1 + extension_len, 4])
  end

  it "round trips boundary-sized inputs" do
    [0, 1, 3, 4, 5, 12, 15, 16, 19, 20, 254, 255, 256, 269, 270, 271, 510, 511,
     512, 65_535, 65_536, 65_537].each do |size|
      buf = Bytes.new(size) { |i| (i &* 31).to_u8! }
      LZ4Spec.round_trip(buf)
    end
  end

  it "round trips compressible page-sized inputs" do
    page = 400 * 1024
    LZ4Spec.round_trip(Bytes.new(page))

    structured = Bytes.new(page)
    (page // 8).times do |i|
      structured[i * 8] = (32 + i % 95).to_u8
      structured[i * 8 + 4] = ((i // 80) % 16).to_u8
    end
    LZ4Spec.round_trip(structured)
  end

  it "round trips deterministic random inputs" do
    random = Random::PCG32.new(0x4C5A_3401)
    256.times do
      input = Bytes.new(random.rand(32 * 1024))
      random.random_bytes(input)
      LZ4Spec.round_trip(input)
    end
  end

  it "raises OutputTooSmall when compressing into a short buffer" do
    expect_raises(TermUtil::LZ4::OutputTooSmall) do
      TermUtil::LZ4.compress("a terminal page needs enough output space".to_slice, Bytes.new(4))
    end
  end

  it "rejects malformed blocks" do
    output = Bytes.new(32)
    expect_raises(TermUtil::LZ4::TruncatedInput) { TermUtil::LZ4.decompress(Bytes[0xF0], output) }
    expect_raises(TermUtil::LZ4::TruncatedInput) { TermUtil::LZ4.decompress(Bytes[0x10, 'a'.ord, 1], output[0, 5]) }
    expect_raises(TermUtil::LZ4::InvalidOffset) { TermUtil::LZ4.decompress(Bytes[0x10, 'a'.ord, 0, 0], output[0, 5]) }
    expect_raises(TermUtil::LZ4::InvalidOffset) { TermUtil::LZ4.decompress(Bytes[0x10, 'a'.ord, 2, 0], output[0, 5]) }
    expect_raises(TermUtil::LZ4::OutputTooSmall) { TermUtil::LZ4.decompress(Bytes[0x10, 'a'.ord, 1, 0], output[0, 4]) }
    expect_raises(TermUtil::LZ4::OutputSizeMismatch) { TermUtil::LZ4.decompress(Bytes[0], output[0, 1]) }
  end

  describe "differential" do
    it "passes the light suite" do
      LZ4Spec.run_suite(LZ4Spec::LIGHT, 0x4C5A_3403_u64)
    end

    # Slow; enable with LZ4_SLOW=1.
    it "passes the exhaustive suite" do
      pending! "set LZ4_SLOW=1 to run" unless ENV.has_key?("LZ4_SLOW")
      4.times { |seed| LZ4Spec.run_suite(LZ4Spec::EXHAUSTIVE, 0x4C5A_4000_u64 + seed) }
    end
  end
end
