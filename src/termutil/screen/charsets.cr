module TermUtil
  class Terminal
    # :nodoc:
    # The character sets G0-G3 can hold.
    enum Charset : UInt8
      ASCII
      DECSpecial
      DECSupplemental
      DECTechnical
      UK
      Dutch
      Finnish
      French
      FrenchCanadian
      German
      Italian
      NorwegianDanish
      Portuguese
      Spanish
      Swedish
      Swiss
      Latin1

      # Whether the set has 96 characters (designated with `-`, `.`, `/`).
      def set96? : Bool
        latin1?
      end
    end

    # :nodoc:
    # Designations, mapping and invocation of character sets.
    module Charsets
      # The final (and the `%` or `"` before it, as the high byte) of each
      # 94-character set's designation.
      DESIGNATE_94 = {
        'B'.ord                    => Charset::ASCII,
        '0'.ord                    => Charset::DECSpecial,
        '<'.ord                    => Charset::DECSupplemental,
        ('%'.ord << 8) | '5'.ord   => Charset::DECSupplemental,
        '>'.ord                    => Charset::DECTechnical,
        'A'.ord                    => Charset::UK,
        '4'.ord                    => Charset::Dutch,
        'C'.ord                    => Charset::Finnish,
        '5'.ord                    => Charset::Finnish,
        'R'.ord                    => Charset::French,
        'f'.ord                    => Charset::French,
        'Q'.ord                    => Charset::FrenchCanadian,
        '9'.ord                    => Charset::FrenchCanadian,
        'K'.ord                    => Charset::German,
        'Y'.ord                    => Charset::Italian,
        'E'.ord                    => Charset::NorwegianDanish,
        '6'.ord                    => Charset::NorwegianDanish,
        '`'.ord                    => Charset::NorwegianDanish,
        ('%'.ord << 8) | '6'.ord   => Charset::Portuguese,
        'Z'.ord                    => Charset::Spanish,
        'H'.ord                    => Charset::Swedish,
        '7'.ord                    => Charset::Swedish,
        '='.ord                    => Charset::Swiss,
      }

      # The final of each 96-character set's designation.
      DESIGNATE_96 = {'A'.ord => Charset::Latin1}

      # The designation reported for each set (DECCIR).
      DESIGNATION = {
        Charset::ASCII => "B", Charset::DECSpecial => "0", Charset::DECSupplemental => "%5",
        Charset::DECTechnical => ">", Charset::UK => "A", Charset::Dutch => "4", Charset::Finnish => "C",
        Charset::French => "R", Charset::FrenchCanadian => "Q", Charset::German => "K", Charset::Italian => "Y",
        Charset::NorwegianDanish => "E", Charset::Portuguese => "%6", Charset::Spanish => "Z",
        Charset::Swedish => "H", Charset::Swiss => "=", Charset::Latin1 => "A",
      }

      # Replacements of each set for the code points 0x20-0x7F; a missing
      # entry keeps the code point.
      private REPLACE = {
        Charset::DECSpecial => {0x5f => 0x00a0, 0x60 => 0x25c6, 0x61 => 0x2592, 0x62 => 0x2409, 0x63 => 0x240c,
                                0x64 => 0x240d, 0x65 => 0x240a, 0x66 => 0x00b0, 0x67 => 0x00b1, 0x68 => 0x2424,
                                0x69 => 0x240b, 0x6a => 0x2518, 0x6b => 0x2510, 0x6c => 0x250c, 0x6d => 0x2514,
                                0x6e => 0x253c, 0x6f => 0x23ba, 0x70 => 0x23bb, 0x71 => 0x2500, 0x72 => 0x23bc,
                                0x73 => 0x23bd, 0x74 => 0x251c, 0x75 => 0x2524, 0x76 => 0x2534, 0x77 => 0x252c,
                                0x78 => 0x2502, 0x79 => 0x2264, 0x7a => 0x2265, 0x7b => 0x03c0, 0x7c => 0x2260,
                                0x7d => 0x00a3, 0x7e => 0x00b7},
        Charset::DECTechnical => {0x21 => 0x23b7, 0x22 => 0x250c, 0x23 => 0x2500, 0x24 => 0x2320, 0x25 => 0x2321,
                                  0x26 => 0x2502, 0x27 => 0x23a1, 0x28 => 0x23a3, 0x29 => 0x23a4, 0x2a => 0x23a6,
                                  0x2b => 0x239b, 0x2c => 0x239d, 0x2d => 0x239e, 0x2e => 0x23a0, 0x2f => 0x23a8,
                                  0x30 => 0x23ac, 0x3c => 0x2264, 0x3d => 0x2260, 0x3e => 0x2265, 0x3f => 0x222b,
                                  0x40 => 0x2234, 0x41 => 0x221d, 0x42 => 0x221e, 0x43 => 0x00f7, 0x44 => 0x0394,
                                  0x45 => 0x2207, 0x46 => 0x03a6, 0x47 => 0x0393, 0x48 => 0x223c, 0x49 => 0x2243,
                                  0x4a => 0x0398, 0x4b => 0x00d7, 0x4c => 0x039b, 0x4d => 0x21d4, 0x4e => 0x21d2,
                                  0x4f => 0x2261, 0x50 => 0x03a0, 0x51 => 0x03a8, 0x53 => 0x03a3, 0x56 => 0x221a,
                                  0x57 => 0x03a9, 0x58 => 0x039e, 0x59 => 0x03a5, 0x5a => 0x2282, 0x5b => 0x2283,
                                  0x5c => 0x2229, 0x5d => 0x222a, 0x5e => 0x2227, 0x5f => 0x2228, 0x60 => 0x00ac,
                                  0x61 => 0x03b1, 0x62 => 0x03b2, 0x63 => 0x03c7, 0x64 => 0x03b4, 0x65 => 0x03b5,
                                  0x66 => 0x03c6, 0x67 => 0x03b3, 0x68 => 0x03b7, 0x69 => 0x03b9, 0x6a => 0x03b8,
                                  0x6b => 0x03ba, 0x6c => 0x03bb, 0x6e => 0x03bd, 0x6f => 0x2202, 0x70 => 0x03c0,
                                  0x71 => 0x03c8, 0x72 => 0x03c1, 0x73 => 0x03c3, 0x74 => 0x03c4, 0x76 => 0x0192,
                                  0x77 => 0x03c9, 0x78 => 0x03be, 0x79 => 0x03c5, 0x7a => 0x03b6, 0x7b => 0x2190,
                                  0x7c => 0x2191, 0x7d => 0x2192, 0x7e => 0x2193},
        Charset::UK              => {0x23 => 0x00a3},
        Charset::Dutch           => {0x23 => 0x00a3, 0x40 => 0x00be, 0x5b => 0x0133, 0x5c => 0x00bd, 0x5d => 0x007c,
                                     0x7b => 0x00a8, 0x7c => 0x0192, 0x7d => 0x00bc, 0x7e => 0x00b4},
        Charset::Finnish => {0x5b => 0x00c4, 0x5c => 0x00d6, 0x5d => 0x00c5, 0x5e => 0x00dc, 0x60 => 0x00e9,
                             0x7b => 0x00e4, 0x7c => 0x00f6, 0x7d => 0x00e5, 0x7e => 0x00fc},
        Charset::French => {0x23 => 0x00a3, 0x40 => 0x00e0, 0x5b => 0x00b0, 0x5c => 0x00e7, 0x5d => 0x00a7,
                            0x7b => 0x00e9, 0x7c => 0x00f9, 0x7d => 0x00e8, 0x7e => 0x00a8},
        Charset::FrenchCanadian => {0x40 => 0x00e0, 0x5b => 0x00e2, 0x5c => 0x00e7, 0x5d => 0x00ea, 0x5e => 0x00ee,
                                    0x60 => 0x00f4, 0x7b => 0x00e9, 0x7c => 0x00f9, 0x7d => 0x00e8, 0x7e => 0x00fb},
        Charset::German => {0x40 => 0x00a7, 0x5b => 0x00c4, 0x5c => 0x00d6, 0x5d => 0x00dc, 0x7b => 0x00e4,
                            0x7c => 0x00f6, 0x7d => 0x00fc, 0x7e => 0x00df},
        Charset::Italian => {0x23 => 0x00a3, 0x40 => 0x00a7, 0x5b => 0x00b0, 0x5c => 0x00e7, 0x5d => 0x00e9,
                             0x60 => 0x00f9, 0x7b => 0x00e0, 0x7c => 0x00f2, 0x7d => 0x00e8, 0x7e => 0x00ec},
        Charset::NorwegianDanish => {0x40 => 0x00c4, 0x5b => 0x00c6, 0x5c => 0x00d8, 0x5d => 0x00c5, 0x5e => 0x00dc,
                                     0x60 => 0x00e4, 0x7b => 0x00e6, 0x7c => 0x00f8, 0x7d => 0x00e5, 0x7e => 0x00fc},
        Charset::Portuguese => {0x5b => 0x00c3, 0x5c => 0x00c7, 0x5d => 0x00d5, 0x7b => 0x00e3, 0x7c => 0x00e7,
                                0x7d => 0x00f5},
        Charset::Spanish => {0x23 => 0x00a3, 0x40 => 0x00a7, 0x5b => 0x00a1, 0x5c => 0x00d1, 0x5d => 0x00bf,
                             0x7b => 0x00b0, 0x7c => 0x00f1, 0x7d => 0x00e7},
        Charset::Swedish => {0x40 => 0x00c9, 0x5b => 0x00c4, 0x5c => 0x00d6, 0x5d => 0x00c5, 0x5e => 0x00dc,
                             0x60 => 0x00e9, 0x7b => 0x00e4, 0x7c => 0x00f6, 0x7d => 0x00e5, 0x7e => 0x00fc},
        Charset::Swiss => {0x23 => 0x00f9, 0x40 => 0x00e0, 0x5b => 0x00e9, 0x5c => 0x00e7, 0x5d => 0x00ea,
                           0x5e => 0x00ee, 0x5f => 0x00e8, 0x60 => 0x00f4, 0x7b => 0x00e4, 0x7c => 0x00f6,
                           0x7d => 0x00fc, 0x7e => 0x00fb},
      }

      # Code points of the DEC Supplemental Graphic set that differ from
      # ISO Latin-1 (0x20-0x7F, shifted up by 0x80 there).
      private SUPPLEMENTAL = {0x28 => 0x00a4, 0x57 => 0x0152, 0x5d => 0x0178, 0x77 => 0x0153, 0x7d => 0x00ff}

      # Per set, the code point each of 0x00-0x7F stands for.
      private TABLES = begin
        Charset.values.map do |set|
          table = Slice(UInt32).new(128) { |i| i.to_u32 }
          case set
          when .latin1?
            (0x20..0x7f).each { |i| table[i] = (i + 0x80).to_u32 }
          when .dec_supplemental?
            (0x21..0x7e).each { |i| table[i] = (i + 0x80).to_u32 }
            SUPPLEMENTAL.each { |k, v| table[k] = v.to_u32 }
          else
            REPLACE[set]?.try &.each { |k, v| table[k] = v.to_u32 }
          end
          table
        end
      end

      # Returns what *rune* (below 0x80) stands for in *set*.
      @[AlwaysInline]
      def self.map(set : Charset, rune : UInt32) : UInt32
        TABLES.unsafe_fetch(set.value).unsafe_fetch(rune)
      end
    end

    # :nodoc:
    # The sets designated to G0-G3 and the ones invoked into GL and GR.
    struct CharsetState
      @g = StaticArray(Charset, 4).new(Charset::ASCII)
      # The set GL holds (0-3).
      property gl = 0
      # The set GR holds (0-3).
      property gr = 2
      # The set a single shift (SS2, SS3) invokes for the next character, -1: none.
      property single = -1

      def initialize
        @g[2] = Charset::DECSupplemental
        @g[3] = Charset::DECSupplemental
      end

      def [](i : Int32) : Charset
        @g[i]
      end

      def []=(i : Int32, set : Charset) : Charset
        @g[i] = set
      end

      # Whether printing ASCII needs no mapping.
      def plain? : Bool
        @single < 0 && @g[@gl].ascii?
      end

      # Maps *rune* through GL (or the single shift), ending the single shift.
      @[AlwaysInline]
      def map(rune : UInt32) : UInt32
        if @single >= 0
          set = @g[@single]
          @single = -1
        else
          set = @g[@gl]
        end
        return rune if rune >= 0x80 || set.ascii?
        return rune if rune == 0x20 && !set.set96?
        Charsets.map(set, rune)
      end
    end
  end
end
