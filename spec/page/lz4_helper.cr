require "spec"
require "../../src/termutil"

# Port of Ghostty's lz4.zig unit tests and lz4_differential.zig property tests.
module LZ4Spec
  extend self

  # Mirrors the compressor's documented guarantees; independent of the codec.
  LAST_LITERALS    =  5
  MATCH_FIND_LIMIT = 12

  # Guard bytes around decode buffers; Crystal has no bounds-checked pointer
  # build, so out-of-bounds writes are detected through these canaries.
  GUARD      =      64
  GUARD_BYTE = 0xA5_u8

  BOUNDARY_SIZES = [
    0, 1, 2, 3, 4, 5, 6, 7,
    8, 9, 11, 12, 13, 14, 15, 16,
    17, 18, 19, 20, 31, 32, 33, 63,
    64, 65, 254, 255, 256, 269, 270, 271,
    272, 1023, 1024, 4095, 4096, 4097,
  ]

  WORDS = [
    "the", "terminal", "page", "compress",
    "row", "cell", "style", "zig",
    "lz4", "block", "offset", "match",
    "a", "of", "and", "literal",
    "0x00", "0xFF", "    ", "\r\n",
    "-----", "=", "pub fn", "const",
  ].map(&.to_slice)

  enum Generator
    RandomBytes
    Runs
    Periodic
    Cells
    Words
    Sparse
    Mixed

    def fill(random : Random, buf : Bytes) : Nil
      case self
      in .random_bytes?
        random.random_bytes(buf)
      in .runs?
        i = 0
        while i < buf.size
          run = Math.min(random.rand(1..300), buf.size - i)
          buf[i, run].fill(random.rand(UInt8))
          i += run
        end
      in .periodic?
        LZ4Spec.fill_periodic(random, buf, random.rand(1..40))
      in .cells?
        i = 0
        while i + 8 <= buf.size
          cell = buf[i, 8]
          if i >= 8 && random.next_bool
            back = 8 * random.rand(1..Math.min(i // 8, 256))
            cell.copy_from(buf[i - back, 8])
          else
            cell.fill(0_u8)
            cell[0] = 32_u8 + random.rand(95).to_u8
            cell[1] = random.rand(4).to_u8
          end
          i += 8
        end
        random.random_bytes(buf[i..])
      in .words?
        i = 0
        while i < buf.size
          word = WORDS[random.rand(WORDS.size)]
          n = Math.min(word.size, buf.size - i)
          buf[i, n].copy_from(word[0, n])
          i += n
          if i < buf.size
            buf[i] = random.next_bool ? 32_u8 : 10_u8
            i += 1
          end
        end
      in .sparse?
        buf.fill(0_u8)
        return if buf.empty?
        (buf.size // 32 + 1).times { buf[random.rand(buf.size)] = random.rand(UInt8) }
      in .mixed?
        i = 0
        while i < buf.size
          segment = Math.min(random.rand(1..2048), buf.size - i)
          sub = Generator.values.sample(random)
          sub.fill(random, buf[i, segment]) unless sub.mixed?
          i += segment
        end
      end
    end
  end

  def fill_periodic(random : Random, buf : Bytes, period : Int32) : Nil
    return if buf.empty?
    head = Math.min(period, buf.size)
    random.random_bytes(buf[0, head])
    (head...buf.size).each { |i| buf[i] = buf[i - period] }
  end

  record Budget,
    sweep_max : Int32,
    random_inputs : Int32,
    random_max : Int32,
    periods : Array(Int32),
    period_len : Int32,
    mutations : Int32 do
    def max_input : Int32
      Math.max(random_max, Math.max(period_len, BOUNDARY_SIZES.last))
    end
  end

  LIGHT = Budget.new(
    sweep_max: 96,
    random_inputs: 24,
    random_max: 32 * 1024,
    periods: [1, 2, 3, 4, 8, 9, 17, 65534, 65535, 65536, 65537],
    period_len: 160 * 1024,
    mutations: 64,
  )

  EXHAUSTIVE = Budget.new(
    sweep_max: 2048,
    random_inputs: 512,
    random_max: 512 * 1024,
    periods: [
      1, 2, 3, 4, 5, 6, 7, 8,
      9, 10, 11, 12, 13, 14, 15, 16,
      17, 18, 19, 23, 24, 31, 32, 33,
      48, 63, 64, 65, 127, 128, 255, 256,
      257, 4095, 4096, 32768, 65533, 65534, 65535, 65536,
      65537, 65538,
    ],
    period_len: 320 * 1024,
    mutations: 4096,
  )

  class Workspace
    getter input : Bytes
    getter encoded : Bytes
    getter table = TermUtil::LZ4::HashTable.new

    # Decode area with guard regions on both sides; one extra byte allows
    # testing an output larger than the exact size.
    @guarded : Bytes

    def initialize(max_input : Int32)
      @input = Bytes.new(max_input)
      @encoded = Bytes.new(TermUtil::LZ4.compress_bound(max_input))
      @guarded = Bytes.new(GUARD + max_input + 1 + GUARD)
    end

    def decoded(size : Int32) : Bytes
      @guarded.fill(GUARD_BYTE)
      @guarded[GUARD, size]
    end

    def guards_intact?(size : Int32) : Bool
      @guarded[0, GUARD].all?(GUARD_BYTE) &&
        @guarded[GUARD + size..].all?(GUARD_BYTE)
    end
  end

  def round_trip(input : Bytes) : Nil
    encoded = Bytes.new(TermUtil::LZ4.compress_bound(input.size))
    decoded = Bytes.new(input.size)
    size = TermUtil::LZ4.compress(input, encoded, TermUtil::LZ4::HashTable.new)
    TermUtil::LZ4.decompress(encoded[0, size], decoded).should eq(input.size)
    decoded.should eq(input)
  end

  # Verifies bound, structure, exact round trip and wrong-size rejection.
  def codec_properties(ws : Workspace, input : Bytes) : Int32
    encoded_size = TermUtil::LZ4.compress(input, ws.encoded, ws.table)
    encoded_size.should be <= TermUtil::LZ4.compress_bound(input.size)
    encoded = ws.encoded[0, encoded_size]

    valid_block(encoded, input.size)

    output = ws.decoded(input.size)
    output.fill(0xAA_u8)
    TermUtil::LZ4.decompress(encoded, output).should eq(input.size)
    output.should eq(input)
    ws.guards_intact?(input.size).should be_true

    if input.size > 0
      expect_raises(TermUtil::LZ4::OutputTooSmall) { TermUtil::LZ4.decompress(encoded, ws.decoded(input.size - 1)) }
      ws.guards_intact?(input.size - 1).should be_true
    end
    expect_raises(TermUtil::LZ4::OutputSizeMismatch) { TermUtil::LZ4.decompress(encoded, ws.decoded(input.size + 1)) }
    ws.guards_intact?(input.size + 1).should be_true

    encoded_size
  end

  # Independent walker for the block format and the compressor's guarantees.
  def valid_block(encoded : Bytes, raw_size : Int32) : Nil
    ip = 0
    op = 0
    last_match_end = 0

    loop do
      (ip < encoded.size).should be_true
      token = encoded[ip].to_i32
      ip += 1

      literal_len = token >> 4
      literal_len += read_extension(encoded, pointerof(ip)) if literal_len == 15
      (encoded.size - ip >= literal_len).should be_true
      ip += literal_len
      op += literal_len

      if ip == encoded.size
        op.should eq(raw_size)
        (raw_size - last_match_end >= LAST_LITERALS).should be_true if last_match_end > 0
        return
      end

      (encoded.size - ip >= 2).should be_true
      offset = encoded[ip].to_i32 | (encoded[ip + 1].to_i32 << 8)
      ip += 2
      (offset >= 1).should be_true
      (offset <= op).should be_true

      (op + MATCH_FIND_LIMIT <= raw_size).should be_true
      match_len = (token & 0x0F) + 4
      match_len += read_extension(encoded, pointerof(ip)) if token & 0x0F == 15
      op += match_len
      (op + LAST_LITERALS <= raw_size).should be_true
      last_match_end = op
    end
  end

  def read_extension(encoded : Bytes, ip : Int32*) : Int32
    total = 0
    loop do
      (ip.value < encoded.size).should be_true
      value = encoded[ip.value]
      ip.value += 1
      total += value
      return total if value != 255
    end
  end

  # Decodes corruptions of a valid block. Any outcome but an out-of-bounds
  # write or a non-LZ4 exception is acceptable.
  def mutation_safety(ws : Workspace, random : Random, encoded_size : Int32, raw_size : Int32, mutations : Int32) : Nil
    original = ws.encoded[0, encoded_size].dup

    mutations.times do
      block = ws.encoded[0, encoded_size]
      block.copy_from(original)

      case random.rand(4)
      when 0
        random.rand(1..8).times do
          block[random.rand(block.size)] ^= 1_u8 << random.rand(8)
        end
      when 1
        block[random.rand(block.size)] = random.rand(UInt8)
      when 2
        at = random.rand(block.size)
        span = Math.min(random.rand(1..16), block.size - at)
        random.random_bytes(block[at, span])
      end

      size = random.next_bool ? random.rand(0..block.size) : block.size
      decode_any(block[0, size], ws, raw_size)
    end
  end

  def decode_any(block : Bytes, ws : Workspace, raw_size : Int32) : Nil
    TermUtil::LZ4.decompress(block, ws.decoded(raw_size))
  rescue TermUtil::LZ4::Error
  ensure
    ws.guards_intact?(raw_size).should be_true
  end

  def run_suite(budget : Budget, seed : UInt64) : Nil
    random = Random::PCG32.new(seed)
    ws = Workspace.new(budget.max_input)

    Generator.each do |gen|
      BOUNDARY_SIZES.each do |size|
        input = ws.input[0, size]
        gen.fill(random, input)
        codec_properties(ws, input)
      end

      (0..budget.sweep_max).each do |size|
        input = ws.input[0, size]
        gen.fill(random, input)
        codec_properties(ws, input)
      end
    end

    budget.random_inputs.times do
      gen = Generator.values.sample(random)
      scale = random.rand
      size = (scale * scale * budget.random_max).to_i32
      input = ws.input[0, size]
      gen.fill(random, input)
      encoded_size = codec_properties(ws, input)
      mutation_safety(ws, random, encoded_size, input.size, budget.mutations // budget.random_inputs + 1)
    end

    budget.periods.each do |period|
      input = ws.input[0, budget.period_len]
      fill_periodic(random, input, period)
      codec_properties(ws, input)
    end

    input = ws.input[0, Math.min(16 * 1024, budget.random_max)]
    Generator::Words.fill(random, input)
    encoded_size = codec_properties(ws, input)
    mutation_safety(ws, random, encoded_size, input.size, budget.mutations)

    original = ws.encoded[0, encoded_size].dup
    (0...encoded_size).each do |prefix|
      decode_any(original[0, prefix], ws, input.size)
    end
  end
end
