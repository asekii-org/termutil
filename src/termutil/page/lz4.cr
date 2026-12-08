module TermUtil
  # :nodoc:
  #
  # Encodes and decodes raw LZ4 blocks.
  #
  # A raw block does not record its decoded size: store the size alongside the
  # block and pass an exactly sized buffer to `.decompress`. Neither method
  # allocates when given a `HashTable`; the caller supplies every buffer.
  #
  # ```
  # input = "hello hello hello hello hello".to_slice
  # encoded = Bytes.new(LZ4.compress_bound(input.size))
  # encoded = encoded[0, LZ4.compress(input, encoded)]
  #
  # decoded = Bytes.new(input.size)
  # LZ4.decompress(encoded, decoded)
  # ```
  module LZ4
    # Port of Ghostty's src/terminal/compress/lz4.zig (raw block format only).
    # Format: https://github.com/lz4/lz4/blob/dev/doc/lz4_Block_format.md
    #
    # Sequence: token | literal length ext | literals | offset u16le | match length ext.
    # Token high nibble = literal length, low nibble = match length - 4; 15 means
    # extension bytes follow, each adds its value, 255 means another follows.
    # The final sequence holds literals only. The compressor keeps the last five
    # bytes literal and starts no match in the final twelve, so its output suits
    # decoders that copy in wide units.
    #
    # Compression: fast LZ4 strategy. 4096-entry table, each u32 packs the low
    # 16 bits of the two most recent positions per hash (0xFFFF = empty). Long
    # literal runs skip input with growing steps; matches extend a word at a time.
    #
    # Decompression: short literal runs and short matches are copied with fixed
    # wide copies guarded by buffer margins. Writing past a run's logical end is
    # safe inside the output buffer because decoding is strictly in order.
    #
    # Positions, sizes and lengths are Int64 and use wrapping operators (&+, &-).
    # Every position lies within a buffer of at most Int32::MAX bytes and moves
    # only after a bounds check, so nothing can wrap. Checked Int32 arithmetic
    # adds an overflow branch per operation; wrapping Int32 indices must be
    # sign-extended on every access, which doubles the latency of tight store
    # loops. Pointer#- negates its argument with a check, so pointers are
    # offset with `ptr + (a &- b)`.
    #
    # Word loads assume a little-endian target, the only byte order Crystal
    # supports (IO::ByteFormat::SystemEndian is LittleEndian).

    # Largest input size accepted by `.compress` and `.compress_bound`.
    MAX_INPUT_SIZE = 0x7E000000

    private MIN_MATCH        =                 4
    private LAST_LITERALS    =                 5
    private MATCH_FIND_LIMIT =                12
    private HASH_LOG         =                12
    private HASH_MULTIPLIER  = 2_654_435_761_u32

    # Base class of every error raised by `LZ4`.
    class Error < Exception
    end

    # Raised when an input exceeds `MAX_INPUT_SIZE`.
    class InputTooLarge < Error
      def initialize(message = "Input exceeds LZ4::MAX_INPUT_SIZE")
        super
      end
    end

    # Raised when the output buffer cannot hold the result.
    class OutputTooSmall < Error
      def initialize(message = "Output buffer too small")
        super
      end
    end

    # Raised when an encoded block ends in the middle of a sequence.
    class TruncatedInput < Error
      def initialize(message = "Truncated LZ4 block")
        super
      end
    end

    # Raised when a match offset is zero or points before the decoded output.
    class InvalidOffset < Error
      def initialize(message = "Invalid LZ4 match offset")
        super
      end
    end

    # Raised when a block ends before filling the output buffer.
    class OutputSizeMismatch < Error
      def initialize(message = "LZ4 block shorter than output buffer")
        super
      end
    end

    # Scratch memory for `LZ4.compress`.
    #
    # One table serves any number of sequential calls; concurrent calls need
    # separate tables.
    class HashTable
      @slots = StaticArray(UInt32, 4096).new(UInt32::MAX)

      # :nodoc:
      # Marks every slot empty and returns a pointer to the first one.
      protected def reset : UInt32*
        @slots.fill(UInt32::MAX)
        @slots.to_unsafe
      end
    end

    # Returns the maximum encoded size of an input of *input_size* bytes.
    #
    # Raises `InputTooLarge` when *input_size* exceeds `MAX_INPUT_SIZE`.
    def self.compress_bound(input_size : Int) : Int32
      raise InputTooLarge.new if input_size > MAX_INPUT_SIZE
      size = input_size.to_i32
      size + size // 255 + 16
    end

    # Compresses *input* into *output* as a raw LZ4 block and returns the
    # encoded size.
    #
    # *input* and *output* must not overlap. Passing a reused *table* avoids
    # allocating one per call. An *output* of `.compress_bound` bytes always
    # suffices. Raises `InputTooLarge` or `OutputTooSmall`.
    def self.compress(input : Bytes, output : Bytes, table : HashTable = HashTable.new) : Int32
      raise InputTooLarge.new if input.size > MAX_INPUT_SIZE

      slots = table.reset
      src = input.to_unsafe
      dst = output.to_unsafe
      size = input.size.to_i64
      capacity = output.size.to_i64

      # ip: current input position; anchor: first literal not yet emitted;
      # op: next output position.
      op = 0_i64
      anchor = 0_i64

      if size >= MATCH_FIND_LIMIT
        search_end = size &- MATCH_FIND_LIMIT
        match_end_limit = size &- LAST_LITERALS
        ip = 0_i64
        attempts = 0_i64

        while ip <= search_end
          sequence = load(UInt32, src + ip)
          hash = hash_sequence(sequence)
          candidates = slots[hash]
          remember_position(slots, hash, ip)

          distance = candidate_distance(ip, candidates.to_u16!)
          distance = candidate_distance(ip, (candidates >> 16).to_u16!) if distance == 0
          if distance == 0
            ip, attempts = advance_search(ip, anchor, attempts)
            next
          end
          match_pos = ip &- distance

          if load(UInt32, src + match_pos) != sequence
            # Nearest candidate collided. The older one must match one byte past
            # the minimum so stale minimum-length matches are not emitted.
            distance = candidate_distance(ip, (candidates >> 16).to_u16!)
            older = ip &- distance
            if distance != 0 && load(UInt32, src + older) == sequence &&
               src[older &+ MIN_MATCH] == src[ip &+ MIN_MATCH]
              match_pos = older
            else
              ip, attempts = advance_search(ip, anchor, attempts)
              next
            end
          end

          ip, match_pos = match_begin(src, ip, match_pos, anchor)
          match_end = match_end(src, ip &+ MIN_MATCH, match_pos &+ MIN_MATCH, match_end_limit)

          op = emit_sequence(dst, capacity, op, src + anchor, ip &- anchor, ip &- match_pos, match_end &- ip)

          # Seed one position near the match end so an adjacent repeated record
          # can refer back into this match.
          if match_end >= 2 && match_end &- 2 &+ MIN_MATCH <= size
            seed = match_end &- 2
            remember_position(slots, hash_sequence(load(UInt32, src + seed)), seed)
          end

          ip = match_end
          anchor = ip
          attempts = 0_i64
        end
      end

      emit_last_literals(dst, capacity, op, src + anchor, size &- anchor).to_i32!
    end

    # Decompresses the raw LZ4 block *input* into *output* and returns
    # `output.size`.
    #
    # *output* must have exactly the decoded size and must not overlap *input*.
    # Raises `TruncatedInput`, `InvalidOffset`, `OutputTooSmall` or
    # `OutputSizeMismatch` for malformed blocks or a wrongly sized *output*.
    def self.decompress(input : Bytes, output : Bytes) : Int32
      src = input.to_unsafe
      dst = output.to_unsafe
      in_size = input.size.to_i64
      out_size = output.size.to_i64
      ip = 0_i64
      op = 0_i64

      loop do
        # Also accepts the empty block: a zero token without literals.
        if ip == in_size
          raise OutputSizeMismatch.new unless op == out_size
          return op.to_i32!
        end

        token = src[ip].to_i32
        ip &+= 1

        nibble = token >> 4
        if nibble != 15 && Math.min(in_size &- ip, out_size &- op) >= 16
          # At most 14 literals; one 16-byte copy covers them.
          (dst + op).copy_from(src + ip, 16)
          literal_len = nibble.to_i64
        else
          literal_len, ip = decode_length(src, in_size, ip, nibble)
          raise TruncatedInput.new if literal_len > in_size &- ip
          raise OutputTooSmall.new if literal_len > out_size &- op
          (dst + op).copy_from(src + ip, literal_len)
        end
        ip &+= literal_len
        op &+= literal_len

        # Ending right after the literals marks the final sequence.
        if ip == in_size
          raise OutputSizeMismatch.new unless op == out_size
          return op.to_i32!
        end

        raise TruncatedInput.new if in_size &- ip < 2
        offset = src[ip].to_i64 | (src[ip &+ 1].to_i64 << 8)
        ip &+= 2
        raise InvalidOffset.new if offset == 0 || offset > op

        match_nibble = token & 0x0F

        # A nibble-sized match spans at most 18 bytes. With offset >= 8 each load
        # lies a full word behind any store it could observe.
        if match_nibble != 15 && offset >= 8 && out_size &- op >= 18
          match = dst + (op &- offset)
          (dst + op).copy_from(match, 8)
          (dst + op + 8).copy_from(match + 8, 8)
          (dst + op + 16).copy_from(match + 16, 2)
          op &+= match_nibble &+ MIN_MATCH
          next
        end

        match_len, ip = decode_length(src, in_size, ip, match_nibble)
        match_len &+= MIN_MATCH
        raise OutputTooSmall.new if match_len > out_size &- op

        copy_match(dst, out_size, op, offset, match_len)
        op &+= match_len
      end
    end

    # Writes one non-final sequence and returns the next output position. The
    # full size is checked first so a failure never leaves a partial sequence.
    @[AlwaysInline]
    private def self.emit_sequence(dst : UInt8*, capacity : Int64, op : Int64,
                                   literals : UInt8*, literal_len : Int64,
                                   offset : Int64, match_len : Int64) : Int64
      encoded_match_len = match_len &- MIN_MATCH
      required = 1 &+ encoded_length_bytes(literal_len) &+ literal_len &+
                 2 &+ encoded_length_bytes(encoded_match_len)
      raise OutputTooSmall.new if required > capacity &- op

      dst[op] = ((Math.min(literal_len, 15) << 4) | Math.min(encoded_match_len, 15)).to_u8!
      op &+= 1

      op = write_length(dst, op, literal_len &- 15) if literal_len >= 15
      (dst + op).copy_from(literals, literal_len)
      op &+= literal_len

      dst[op] = offset.to_u8!
      dst[op &+ 1] = (offset >> 8).to_u8!
      op &+= 2

      op = write_length(dst, op, encoded_match_len &- 15) if encoded_match_len >= 15
      op
    end

    # Writes the literal-only sequence that terminates every block and returns
    # the final output size.
    private def self.emit_last_literals(dst : UInt8*, capacity : Int64, op : Int64,
                                        literals : UInt8*, literal_len : Int64) : Int64
      required = 1 &+ encoded_length_bytes(literal_len) &+ literal_len
      raise OutputTooSmall.new if required > capacity &- op

      dst[op] = (Math.min(literal_len, 15) << 4).to_u8!
      op &+= 1
      op = write_length(dst, op, literal_len &- 15) if literal_len >= 15
      (dst + op).copy_from(literals, literal_len)
      op &+ literal_len
    end

    # Number of extension bytes for a length; an exact multiple of 255 needs a
    # final zero byte.
    @[AlwaysInline]
    private def self.encoded_length_bytes(length : Int64) : Int64
      length < 15 ? 0_i64 : (length &- 15) // 255 &+ 1
    end

    # Writes the extension bytes of *length* and returns the next position.
    private def self.write_length(dst : UInt8*, op : Int64, length : Int64) : Int64
      while length >= 255
        dst[op] = 255_u8
        op &+= 1
        length &-= 255
      end
      dst[op] = length.to_u8!
      op &+ 1
    end

    # Decodes a length from its nibble and extension bytes. Returns the length
    # and the next position. Each input byte adds at most 255, so hostile
    # extension runs cannot overflow an Int64.
    @[AlwaysInline]
    private def self.decode_length(src : UInt8*, in_size : Int64, ip : Int64, nibble : Int32) : {Int64, Int64}
      length = nibble.to_i64
      return {length, ip} if nibble != 15

      loop do
        raise TruncatedInput.new if ip >= in_size
        value = src[ip]
        ip &+= 1
        length &+= value
        return {length, ip} if value != 255
      end
    end

    # Copies a match from *offset* bytes behind *op*. The caller guarantees
    # op + match_len <= out_size. Wide stores may overrun the match end but stay
    # within the buffer; the bytewise tail finishes the rest.
    private def self.copy_match(dst : UInt8*, out_size : Int64, op : Int64, offset : Int64, match_len : Int64) : Nil
      finish = op &+ match_len

      # A distant source never overlaps; one memcpy moves long matches.
      if offset >= match_len && match_len >= 64
        (dst + op).copy_from(dst + (op &- offset), match_len)
        return
      end

      case offset
      when 1, 2, 4, 8
        # Periods dividing the word size expand into one repeated pattern word,
        # so long runs become independent stores.
        pattern =
          case offset
          when 1 then dst[op &- 1].to_u64 &* 0x0101_0101_0101_0101_u64
          when 2 then load(UInt16, dst + (op &- 2)).to_u64 &* 0x0001_0001_0001_0001_u64
          when 4 then load(UInt32, dst + (op &- 4)).to_u64 &* 0x0000_0001_0000_0001_u64
          else        load(UInt64, dst + (op &- 8))
          end
        limit = Math.min(finish, out_size &- 7)
        while op < limit
          store(dst + op, pattern)
          op &+= 8
        end
      else
        # Wide copies are overlap-safe once the offset covers the copy unit.
        # Offsets 3, 5, 6 and 7 use the bytewise loop.
        if offset >= 16
          limit = Math.min(finish, out_size &- 15)
          while op < limit
            (dst + op).copy_from(dst + (op &- offset), 16)
            op &+= 16
          end
        elsif offset >= 8
          limit = Math.min(finish, out_size &- 7)
          while op < limit
            (dst + op).copy_from(dst + (op &- offset), 8)
            op &+= 8
          end
        end
      end

      while op < finish
        dst[op] = dst[op &- offset]
        op &+= 1
      end
    end

    # Extends a match backwards without crossing *anchor* or the input start.
    # Returns the new position and candidate, which keep their distance.
    private def self.match_begin(src : UInt8*, position : Int64, candidate : Int64, anchor : Int64) : {Int64, Int64}
      while Math.min(position &- anchor, candidate) >= 8
        difference = load(UInt64, src + (position &- 8)) ^ load(UInt64, src + (candidate &- 8))
        if difference != 0
          equal = (difference.leading_zeros_count // 8).to_i64!
          return {position &- equal, candidate &- equal}
        end
        position &-= 8
        candidate &-= 8
      end

      while position > anchor && candidate > 0 && src[position &- 1] == src[candidate &- 1]
        position &-= 1
        candidate &-= 1
      end
      {position, candidate}
    end

    # Returns the first position where the runs at *position* and *candidate*
    # differ, or *limit* when they stay equal.
    private def self.match_end(src : UInt8*, position : Int64, candidate : Int64, limit : Int64) : Int64
      while limit &- position >= 8
        difference = load(UInt64, src + position) ^ load(UInt64, src + candidate)
        return position &+ (difference.trailing_zeros_count // 8).to_i64! if difference != 0
        position &+= 8
        candidate &+= 8
      end

      while position < limit && src[position] == src[candidate]
        position &+= 1
        candidate &+= 1
      end
      position
    end

    # Advances through a literal run: every byte for the first KiB, then
    # gradually larger steps for incompressible data.
    @[AlwaysInline]
    private def self.advance_search(ip : Int64, anchor : Int64, attempts : Int64) : {Int64, Int64}
      if attempts == 0
        ip &+= 1
        attempts = 1_i64 if ip &- anchor == 1024
        return {ip, attempts}
      end

      attempts &+= 1
      {ip &+ 1 &+ (attempts >> 6), attempts}
    end

    # Pushes *position* into its slot, moving the previous newest one into the
    # fallback half. Positions whose low bits equal the sentinel are skipped.
    @[AlwaysInline]
    private def self.remember_position(slots : UInt32*, hash : Int32, position : Int64) : Nil
      low = position.to_u16!
      return if low == UInt16::MAX
      slots[hash] = (slots[hash] << 16) | low
    end

    # Returns how far back from *ip* the nearest position with low half
    # *stored* lies, or zero when the half is empty or names *ip* itself.
    # Zero doubles as "no candidate" so the search loop branches on a plain
    # integer instead of a nilable union.
    @[AlwaysInline]
    private def self.candidate_distance(ip : Int64, stored : UInt16) : Int64
      return 0_i64 if stored == UInt16::MAX
      (ip.to_u16! &- stored).to_i64
    end

    @[AlwaysInline]
    private def self.hash_sequence(sequence : UInt32) : Int32
      ((sequence &* HASH_MULTIPLIER) >> (32 - HASH_LOG)).to_i32!
    end

    # Unaligned native-order load; constant-size memcpy lowers to one move.
    @[AlwaysInline]
    private def self.load(type : T.class, pointer : UInt8*) : T forall T
      value = uninitialized T
      pointerof(value).as(UInt8*).copy_from(pointer, sizeof(T))
      value
    end

    @[AlwaysInline]
    private def self.store(pointer : UInt8*, value : T) : Nil forall T
      pointer.copy_from(pointerof(value).as(UInt8*), sizeof(T))
    end
  end
end
