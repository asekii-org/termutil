module TermUtil
  class Terminal
    # :nodoc:
    # How a cell takes its columns.
    enum Width : UInt8
      # One column.
      Narrow
      # The first of two columns.
      Wide
      # The second column of a wide cell.
      Tail
      # The last column of a row whose wide cell went on the next row.
      Head
    end

    # :nodoc:
    # A stored cell, one word. Bits 0-20 the rune (0: never written),
    # 21-22 the `Width`, 23 protected (DECSCA), 24 a grapheme cluster in the
    # page's cluster table, 25 a text sizing block cell in the page's
    # multicell table, 32-47 the style id in the page's `StyleSet`, 48-63
    # the hyperlink id in its `LinkSet`.
    struct Packed
      private RUNE    = 0x1f_ffff_u64
      private WIDTH   =            21
      private PROTECT = 1_u64 << 23
      private CLUSTER = 1_u64 << 24
      private MULTI   = 1_u64 << 25
      private STYLE   = 32
      private LINK    = 48

      EMPTY = new(0_u64)

      getter bits : UInt64

      def initialize(@bits : UInt64)
      end

      def self.new(rune : UInt32, style : UInt16, width : Width = Width::Narrow, guarded : Bool = false,
                   link : UInt16 = 0_u16) : Packed
        bits = (rune.to_u64 & RUNE) | (width.value.to_u64 << WIDTH) | (style.to_u64 << STYLE) | (link.to_u64 << LINK)
        bits |= PROTECT if guarded
        new(bits)
      end

      # A blank cell of *style*.
      def self.blank(style : UInt16) : Packed
        new(style.to_u64 << STYLE)
      end

      @[AlwaysInline]
      def rune : UInt32
        (@bits & RUNE).to_u32!
      end

      @[AlwaysInline]
      def width : Width
        Width.new(((@bits >> WIDTH) & 3).to_u8!)
      end

      @[AlwaysInline]
      def style : UInt16
        (@bits >> STYLE).to_u16!
      end

      @[AlwaysInline]
      def link : UInt16
        (@bits >> LINK).to_u16!
      end

      @[AlwaysInline]
      def multi? : Bool
        @bits & MULTI != 0
      end

      @[AlwaysInline]
      def protected? : Bool
        @bits & PROTECT != 0
      end

      @[AlwaysInline]
      def cluster? : Bool
        @bits & CLUSTER != 0
      end

      # Whether the cell holds no text.
      @[AlwaysInline]
      def blank? : Bool
        @bits & RUNE == 0
      end

      def with_style(style : UInt16) : Packed
        Packed.new((@bits & ~(0xffff_u64 << STYLE)) | (style.to_u64 << STYLE))
      end

      def with_link(link : UInt16) : Packed
        Packed.new((@bits & ~(0xffff_u64 << LINK)) | (link.to_u64 << LINK))
      end

      def with_multi(on : Bool) : Packed
        Packed.new(on ? @bits | MULTI : @bits & ~MULTI)
      end

      def with_width(width : Width) : Packed
        Packed.new((@bits & ~(3_u64 << WIDTH)) | (width.value.to_u64 << WIDTH))
      end

      def with_protected(on : Bool) : Packed
        Packed.new(on ? @bits | PROTECT : @bits & ~PROTECT)
      end

      def with_cluster(on : Bool) : Packed
        Packed.new(on ? @bits | CLUSTER : @bits & ~CLUSTER)
      end
    end
  end
end
