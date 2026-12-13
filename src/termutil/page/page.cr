require "./lz4"
require "./cell"
require "./style"

module TermUtil
  class Terminal
    # :nodoc:
    # Flags of a stored row.
    @[Flags]
    enum RowFlags : UInt32
      # The text goes on on the next row (autowrap).
      Wrapped
      # The row goes on from the row before.
      Continued
      # Changed since the view last read it.
      Dirty
      # DECDWL: double width.
      DoubleWidth
      # DECDHL: top half of double height (and width).
      DoubleTop
      # DECDHL: bottom half of double height (and width).
      DoubleBottom
      # OSC 133 A: a prompt starts on this row.
      Prompt
      # OSC 133 C: command output starts on this row.
      Output
      # OSC 133 D with a status other than 0, on the row of the prompt.
      Failed
      # OSC 133 A `k=s` or P `k=s|c`: a secondary prompt starts on this row.
      SecondaryPrompt
      # OSC 1337 SetMark: the user can jump to this row.
      Mark

      SIZE = DoubleWidth | DoubleTop | DoubleBottom
      # The marks of the line starting on the row, which a reflow keeps.
      MARKS = Prompt | Output | Failed | SecondaryPrompt | Mark
    end

    # :nodoc:
    # The cell blocks of compressed pages, kept for new pages, the scratch
    # space to compress pages in and the pages decompressed again. Each
    # `PageList` has its own, so terminals on different threads share
    # nothing.
    class CellPool
      # Blocks kept for reuse.
      private KEEP = 2
      # Pages decompressed again that stay so; reading further compresses
      # the one decompressed longest ago.
      private THAWED = 4

      @spare = [] of Slice(Packed)
      @spare_clusters = [] of Hash(Int32, String)
      @thawed = Deque(Page).new
      @scratch = Bytes.empty
      @lz4 = LZ4::HashTable.new

      # Returns a block of *size* blank cells.
      def take(size : Int32) : Slice(Packed)
        if cells = @spare.pop?
          return cells.fill(Packed::EMPTY) if cells.size == size
          # The width changed: blocks of the old size fit no page now.
          @spare.clear
        end
        Slice(Packed).new(size, Packed::EMPTY)
      end

      # Keeps *cells*, which nothing else may use any more, for `#take`.
      def give(cells : Slice(Packed)) : Nil
        @spare << cells if @spare.size < KEEP
      end

      # Returns an empty cluster map, one a released page used when kept.
      def take_clusters : Hash(Int32, String)
        @spare_clusters.pop? || {} of Int32 => String
      end

      # Keeps *clusters*, which nothing else may use any more, emptied for
      # `#take_clusters`; their buffers stay, so the next page's map does
      # not grow again from nothing.
      def give_clusters(clusters : Hash(Int32, String)) : Nil
        @spare_clusters << clusters.clear if @spare_clusters.size < KEEP
      end

      # Returns *raw* compressed.
      def compress(raw : Bytes) : Bytes
        bound = LZ4.compress_bound(raw.size)
        @scratch = Bytes.new(bound) if @scratch.size < bound
        n = LZ4.compress(raw, @scratch, @lz4)
        @scratch[0, n].dup
      end

      # Notes that *page* was decompressed, compressing the page
      # decompressed longest ago once more than `THAWED` are.
      def thawed(page : Page) : Nil
        @thawed.delete(page)
        @thawed << page
        @thawed.shift.freeze if @thawed.size > THAWED
      end
    end

    # :nodoc:
    # A block of rows of one width with their own styles and clusters. Rows
    # point at blocks of cells, so rows of a page swap without copying
    # cells. Pages away from the screen are compressed (`#freeze`) and
    # decompressed on access.
    class Page
      # Cells a page holds.
      CELLS = 16384

      getter cols : Int32
      # Rows the page has room for.
      getter capacity : Int32
      # Rows in use.
      getter size = 0
      property prev : Page? = nil
      property next : Page? = nil
      getter styles = StyleSet.new(Style::DEFAULT)
      getter links = LinkSet.new(NO_LINK)
      @clusters : Hash(Int32, String)
      @multis = {} of Int32 => MultiCell
      # Per row: `RowFlags` in the low half, the cell block in the high half.
      @rows : Slice(UInt64)
      @cells : Slice(Packed)
      @frozen : Bytes? = nil
      @pool : CellPool?

      def self.capacity_for(cols : Int32) : Int32
        Math.max(CELLS // Math.max(cols, 1), 1)
      end

      # Pages with a *pool* take their cells from it and can be frozen.
      def initialize(@cols : Int32, @capacity : Int32 = Page.capacity_for(cols), @pool : CellPool? = nil)
        @rows = Slice(UInt64).new(@capacity) { |i| i.to_u64 << 32 }
        @cells = new_cells
        @clusters = @pool.try(&.take_clusters) || {} of Int32 => String
      end

      private def new_cells : Slice(Packed)
        size = @capacity * @cols
        @pool.try(&.take(size)) || Slice(Packed).new(size, Packed::EMPTY)
      end

      def full? : Bool
        @size == @capacity
      end

      def empty? : Bool
        @size == 0
      end

      # Takes the next free row, blank, and returns its index.
      def add_row : Int32
        raise IndexError.new("page full") if full?
        @size += 1
        r = @size - 1
        @rows[r] = (@rows[r] & 0xffff_ffff_0000_0000_u64) | RowFlags::Dirty.value
        r
      end

      # Gives back the last *n* rows, blanking them.
      def drop_rows(n : Int32) : Nil
        n.times do
          r = @size - 1
          clear(r, 0, @cols, Packed::EMPTY)
          @rows[r] = @rows[r] & 0xffff_ffff_0000_0000_u64
          @size -= 1
        end
      end

      @[AlwaysInline]
      def flags(r : Int32) : RowFlags
        RowFlags.new((@rows[r] & 0xffff_ffff_u64).to_u32!)
      end

      @[AlwaysInline]
      def flags=(value : {Int32, RowFlags}) : {Int32, RowFlags}
        r, f = value
        @rows[r] = (@rows[r] & 0xffff_ffff_0000_0000_u64) | f.value
        value
      end

      def set_flags(r : Int32, f : RowFlags) : Nil
        self.flags = {r, f}
      end

      def flag(r : Int32, f : RowFlags, on : Bool) : Nil
        set_flags(r, on ? flags(r) | f : flags(r) & ~f)
      end

      def dirty(r : Int32) : Nil
        @rows[r] |= RowFlags::Dirty.value
      end

      @[AlwaysInline]
      private def base(r : Int32) : Int32
        (@rows[r] >> 32).to_i32! * @cols
      end

      # Returns the cells of row *r*. Writes go through `#write`.
      def row(r : Int32) : Slice(Packed)
        thaw
        @cells[base(r), @cols]
      end

      @[AlwaysInline]
      def [](r : Int32, c : Int32) : Packed
        thaw
        @cells.unsafe_fetch(base(r) + c)
      end

      # Stores *cell* at row *r*, column *c*, counting its style and link
      # and dropping the old cell's style, link, cluster and multicell.
      def write(r : Int32, c : Int32, cell : Packed) : Nil
        thaw
        i = base(r) + c
        old = @cells.unsafe_fetch(i)
        @clusters.delete(i) if old.cluster?
        @multis.delete(i) if old.multi?
        @styles.retain(cell.style)
        @styles.release(old.style)
        @links.retain(cell.link)
        @links.release(old.link)
        @cells[i] = cell.with_cluster(false).with_multi(false)
        @rows[r] |= RowFlags::Dirty.value
      end

      # Writes the ASCII *text* from column *c* of row *r* in style *style*
      # with link *link*, protected with *guarded*.
      def write_ascii(r : Int32, c : Int32, text : Bytes, style : UInt16, guarded : Bool, link : UInt16 = 0_u16) : Nil
        thaw
        i = base(r) + c
        text.each do |b|
          old = @cells.unsafe_fetch(i)
          @clusters.delete(i) if old.cluster?
          @multis.delete(i) if old.multi?
          unless old.style == style
            @styles.retain(style)
            @styles.release(old.style)
          end
          unless old.link == link
            @links.retain(link)
            @links.release(old.link)
          end
          @cells[i] = Packed.new(b.to_u32, style, Width::Narrow, guarded, link)
          i += 1
        end
        @rows[r] |= RowFlags::Dirty.value
      end

      # Changes the style of the cell at *r*, *c* to *style* (an id of this
      # page), keeping its text.
      def restyle(r : Int32, c : Int32, style : UInt16) : Nil
        thaw
        i = base(r) + c
        old = @cells.unsafe_fetch(i)
        return if old.style == style
        @styles.retain(style)
        @styles.release(old.style)
        @cells[i] = old.with_style(style)
        @rows[r] |= RowFlags::Dirty.value
      end

      # Sets the protection flag of the cell at *r*, *c*.
      def protect(r : Int32, c : Int32, on : Bool) : Nil
        thaw
        i = base(r) + c
        @cells[i] = @cells.unsafe_fetch(i).with_protected(on)
      end

      # Writes *cell* to columns *c0* up to *c1* of row *r*.
      def clear(r : Int32, c0 : Int32, c1 : Int32, cell : Packed) : Nil
        (c0...c1).each { |c| write(r, c, cell) }
      end

      # Returns the whole grapheme cluster of the cell at *r*, *c*, nil when
      # it holds one code point.
      def cluster(r : Int32, c : Int32) : String?
        @clusters[base(r) + c]? if self[r, c].cluster?
      end

      # Gives the cell at *r*, *c* the grapheme cluster *text*.
      def set_cluster(r : Int32, c : Int32, text : String) : Nil
        thaw
        i = base(r) + c
        @clusters[i] = text
        @cells[i] = @cells.unsafe_fetch(i).with_cluster(true)
      end

      # Returns the text sizing block place of the cell at *r*, *c*, nil when
      # it is not in one.
      def multi(r : Int32, c : Int32) : MultiCell?
        @multis[base(r) + c]? if self[r, c].multi?
      end

      # Puts the cell at *r*, *c* in a text sizing block at place *m*.
      def set_multi(r : Int32, c : Int32, m : MultiCell) : Nil
        thaw
        i = base(r) + c
        @multis[i] = m
        @cells[i] = @cells.unsafe_fetch(i).with_multi(true)
      end

      # Swaps rows *a* and *b* with their flags, marking both changed.
      def swap(a : Int32, b : Int32) : Nil
        @rows[a], @rows[b] = @rows[b], @rows[a]
        dirty(a)
        dirty(b)
      end

      # Copies the cell at *sr*, *sc* of *src* to *dr*, *dc* of *dst*, with
      # its style, link, cluster and multicell.
      def self.copy(src : Page, sr : Int32, sc : Int32, dst : Page, dr : Int32, dc : Int32) : Nil
        cell = src[sr, sc]
        text = src.cluster(sr, sc)
        multi = src.multi(sr, sc)
        unless src.same?(dst)
          cell = cell.with_style(dst.styles.intern(src.styles[cell.style])) unless cell.style == 0
          cell = cell.with_link(dst.links.intern(src.links[cell.link])) unless cell.link == 0
        end
        dst.write(dr, dc, cell)
        dst.set_cluster(dr, dc, text) if text
        dst.set_multi(dr, dc, multi) if multi
      end

      def frozen? : Bool
        !@frozen.nil?
      end

      # Compresses the cells, giving their block back to the pool; the next
      # access decompresses them, and the pool compresses them again once
      # other pages were decompressed. Does nothing without a pool.
      def freeze : Nil
        return if @frozen
        return unless pool = @pool
        raw = @cells.to_unsafe.as(UInt8*).to_slice(@cells.size * sizeof(Packed))
        @frozen = pool.compress(raw)
        pool.give(@cells)
        @cells = Slice(Packed).empty
      end

      # Gives the cells back to the pool once the page left its list. Any
      # later access finds the page blank.
      def release : Nil
        return unless pool = @pool
        unless @clusters.empty?
          pool.give_clusters(@clusters)
          @clusters = {} of Int32 => String
        end
        return if @frozen
        pool.give(@cells)
        @cells = Slice(Packed).empty
        @frozen = Bytes.empty
      end

      @[AlwaysInline]
      private def thaw : Nil
        unfreeze if @frozen
      end

      private def unfreeze : Nil
        return unless data = @frozen
        @cells = new_cells
        LZ4.decompress(data, @cells.to_unsafe.as(UInt8*).to_slice(@cells.size * sizeof(Packed))) unless data.empty?
        @frozen = nil
        @pool.try &.thawed(self)
      end
    end
  end
end
