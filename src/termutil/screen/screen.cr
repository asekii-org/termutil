require "unicode_width"
require "../page/page_list"
require "../terminal/modes"
require "./charsets"
require "./smooth"

module TermUtil
  class Terminal
    # :nodoc:
    # The cursor with what DECSC saves alongside it.
    struct Cursor
      property x = 0
      property y = 0
      # The last column was written: the next character wraps first.
      property? pending = false
      # The rendition of the text written next.
      property pen = Style::DEFAULT
      # The hyperlink of the text written next (OSC 8).
      property link : Link? = nil
      # DECSCA: text written next is protected from selective erases.
      property? guarded = false
      property charsets = CharsetState.new
      # DECOM as saved by DECSC.
      property? origin = false

      def initialize
      end
    end

    # :nodoc:
    # One screen of text and the VT operations on it: printing, cursor
    # movement, margins, scrolling, erasing, editing and rectangles.
    # Coordinates are 0-based; rectangle bounds are inclusive.
    class Screen
      getter list : PageList
      property cursor = Cursor.new
      getter top = 0
      getter bottom : Int32
      @left = 0
      @right : Int32
      @tabs : Array(Bool)
      @saved : Cursor? = nil
      @placer : UnicodeWidth::Placer
      # The cell the last character went to, for joining a grapheme cluster.
      @last_x = -1
      @last_y = -1
      # The pen's style id in @pen_page while its style set freed @pen_frees ids.
      @pen_page : Page? = nil
      @pen_id = 0_u16
      @pen_frees = 0_u64
      @link_id = 0_u16
      @link_frees = 0_u64
      # Clusters joined lately, by the text before the mark and the mark, so a
      # cluster printed again shares its String. Cleared at JOINS entries.
      @rune_joins = {} of {UInt32, UInt32} => String
      @text_joins = {} of {String, UInt32} => String

      def initialize(cols : Int32, rows : Int32, history : Int32, @modes : Modes, ambiguous : Int32 = 1)
        @list = PageList.new(cols, rows, history)
        @bottom = rows - 1
        @right = cols - 1
        @tabs = Array(Bool).new(cols) { |i| i > 0 && i % 8 == 0 }
        @placer = UnicodeWidth::Placer.new(UnicodeWidth::Policy.new(ambiguous: ambiguous))
      end

      def cols : Int32
        @list.cols
      end

      def rows : Int32
        @list.rows
      end

      # The left margin in effect.
      def left : Int32
        @modes[Mode::LeftRightMargins] ? @left : 0
      end

      # The right margin in effect.
      def right : Int32
        @modes[Mode::LeftRightMargins] ? @right : cols - 1
      end

      # The left and right margins as set, whether in effect or not.
      def lr_margins : {Int32, Int32}
        {@left, @right}
      end

      @[AlwaysInline]
      def ref(y : Int32) : Ref
        @list[y]
      end

      def pen=(style : Style) : Style
        @cursor.pen = style
        @pen_page = nil
        style
      end

      def pen : Style
        @cursor.pen
      end

      def link=(link : Link?) : Link?
        @cursor.link = link
        @pen_page = nil
        link
      end

      def link : Link?
        @cursor.link
      end

      def charsets : CharsetState
        @cursor.charsets
      end

      def charsets=(state : CharsetState) : CharsetState
        @cursor.charsets = state
      end

      def guarded=(on : Bool) : Bool
        @cursor.guarded = on
      end

      # Columns of row *y*: half on double width rows.
      def row_cols(y : Int32) : Int32
        (ref(y).flags & RowFlags::SIZE) != RowFlags::None ? Math.max(cols // 2, 1) : cols
      end

      private def in_margins?(x : Int32, y : Int32) : Bool
        @top <= y <= @bottom && left <= x <= right
      end

      # The last column the cursor may print to.
      private def edge : Int32
        rc = row_cols(@cursor.y) - 1
        @cursor.x <= right ? Math.min(right, rc) : rc
      end

      # The ids of the pen's style and link on *page*.
      private def pen_ids(page : Page) : {UInt16, UInt16}
        unless (cached = @pen_page) && cached.same?(page) && page.styles.frees == @pen_frees &&
               page.links.frees == @link_frees
          @pen_page = page
          @pen_frees = page.styles.frees
          @link_frees = page.links.frees
          @pen_id = @cursor.pen.default? ? 0_u16 : page.styles.intern(@cursor.pen)
          @link_id = (l = @cursor.link) ? page.links.intern(l) : 0_u16
        end
        {@pen_id, @link_id}
      end

      private def pen_id(page : Page) : UInt16
        pen_ids(page)[0]
      end

      # The cell erases leave on *page*: blank, in the pen's background.
      private def blank(page : Page) : Packed
        style = @cursor.pen.blank
        style.default? ? Packed::EMPTY : Packed.blank(page.styles.intern(style))
      end

      # Forgets the cell a combining character would join.
      def break_cluster : Nil
        @placer.reset
        @last_x = -1
      end

      # ---- printing

      # Prints the code point *rune*, mapped through the character sets.
      def print(rune : UInt32) : Nil
        rune = @cursor.charsets.map(rune) if rune < 0x80
        case @placer.put(rune)
        when .start?
          w = @placer.width
          put(rune, w) if w > 0
        when .join?
          join(rune, @placer.width)
        end
      end

      # Prints printable ASCII.
      def print_ascii(bytes : Bytes) : Nil
        unless @placer.plain? && @cursor.charsets.plain? && !@modes[Mode::Insert]
          bytes.each { |b| print(b.to_u32) }
          return
        end
        i = 0
        while i < bytes.size
          if @cursor.pending?
            # The first character of a run past the margin wraps (or not).
            put(bytes[i].to_u32, 1)
            i += 1
            next
          end
          e = edge
          x = @cursor.x
          n = Math.min(bytes.size - i, e - x + 1)
          if n <= 0
            put(bytes[i].to_u32, 1)
            i += 1
            next
          end
          r = ref(@cursor.y)
          split_wide(r, x)
          split_wide(r, x + n - 1)
          id, link = pen_ids(r.page)
          r.page.write_ascii(r.row, x, bytes[i, n], id, @cursor.guarded?, link)
          @last_x = x + n - 1
          @last_y = @cursor.y
          i += n
          if x + n > e
            @cursor.x = e
            @cursor.pending = true
          else
            @cursor.x = x + n
          end
        end
        @placer.plain!(bytes[-1].to_u32, 1)
      end

      private def put(rune : UInt32, w : Int32) : Nil
        if @cursor.pending?
          if @modes[Mode::Autowrap]
            wrap
          else
            @cursor.pending = false
          end
        end
        e = edge
        if w == 2 && @cursor.x >= e
          if @modes[Mode::Autowrap] && e > left
            r = ref(@cursor.y)
            split_wide(r, @cursor.x)
            r.page.write(r.row, @cursor.x, Packed.new(0_u32, 0_u16, Width::Head))
            wrap
            e = edge
          else
            return if e == 0
            @cursor.x = e - 1
          end
        end
        r = ref(@cursor.y)
        page = r.page
        x = @cursor.x
        if @modes[Mode::Insert]
          shift_right(r, x, e, w)
          record_row(@cursor.y)
        end
        split_wide(r, x)
        split_wide(r, x + 1) if w == 2
        id, link = pen_ids(page)
        g = @cursor.guarded?
        page.write(r.row, x, Packed.new(rune, id, w == 2 ? Width::Wide : Width::Narrow, g, link))
        page.write(r.row, x + 1, Packed.new(0_u32, id, Width::Tail, g, link)) if w == 2
        @last_x = x
        @last_y = @cursor.y
        if x + w > e
          @cursor.x = e
          @cursor.pending = true
        else
          @cursor.x = x + w
        end
      end

      # Adds *rune* to the cluster of the cell printed last, which now takes
      # *w* columns.
      private def join(rune : UInt32, w : Int32) : Nil
        return if @last_x < 0 || @last_y >= rows
        r = ref(@last_y)
        page = r.page
        x = @last_x
        cell = r[x]
        text = joined(page.cluster(r.row, x), cell.rune, rune)
        if w == 2 && cell.width.narrow? && x + 1 < row_cols(@last_y) && !(@cursor.pending? && @cursor.x == x)
          split_wide(r, x + 1)
          page.write(r.row, x, cell.with_width(Width::Wide))
          page.write(r.row, x + 1, Packed.new(0_u32, cell.style, Width::Tail, cell.protected?))
          if @cursor.y == @last_y && @cursor.x == x + 1
            if x + 2 > edge
              @cursor.x = edge
              @cursor.pending = true
            else
              @cursor.x = x + 2
            end
          end
        elsif w == 1 && cell.width.wide?
          page.write(r.row, x, cell.with_width(Width::Narrow))
          page.write(r.row, x + 1, Packed.blank(cell.style))
        else
          page.dirty(r.row)
        end
        page.set_cluster(r.row, x, text)
      end

      private JOINS      = 256
      private JOIN_BYTES =  32

      # Returns *cluster*, or *head* without one, followed by *mark*: the
      # String of an earlier join when there is one. Clusters over JOIN_BYTES
      # are not kept, so long runs of marks don't pin their every prefix.
      private def joined(cluster : String?, head : UInt32, mark : UInt32) : String
        if cluster
          return concat(cluster, mark.unsafe_chr) if cluster.bytesize > JOIN_BYTES
          @text_joins.clear if @text_joins.size >= JOINS
          @text_joins.put_if_absent({cluster, mark}) { concat(cluster, mark.unsafe_chr) }
        else
          @rune_joins.clear if @rune_joins.size >= JOINS
          @rune_joins.put_if_absent({head, mark}) { concat(head.unsafe_chr, mark.unsafe_chr) }
        end
      end

      # Returns *text* followed by *mark* in one allocation.
      private def concat(text : String | Char, mark : Char) : String
        n = text.bytesize
        String.new(n + mark.bytesize) do |buf|
          i = 0
          if text.is_a?(String)
            buf.copy_from(text.to_unsafe, n)
            i = n
          else
            text.each_byte { |b| buf[i] = b; i += 1 }
          end
          mark.each_byte { |b| buf[i] = b; i += 1 }
          {i, 0}
        end
      end

      # Blanks the other half of a wide cell at *x* about to be overwritten.
      private def split_wide(r : Ref, x : Int32) : Nil
        return unless 0 <= x < cols
        cell = r[x]
        case cell.width
        when .tail?
          r.page.write(r.row, x - 1, Packed.blank(r[x - 1].style)) if x > 0
          r.page.write(r.row, x, Packed.blank(cell.style))
        when .wide?
          r.page.write(r.row, x + 1, Packed.blank(r[x + 1].style)) if x + 1 < cols
          r.page.write(r.row, x, Packed.blank(cell.style))
        end
      end

      private def wrap : Nil
        r = ref(@cursor.y)
        r.page.flag(r.row, RowFlags::Wrapped, true)
        @cursor.pending = false
        index
        r = ref(@cursor.y)
        r.page.flag(r.row, RowFlags::Continued, true)
        @cursor.x = left
      end

      # ---- cursor

      # Moves the cursor to row *y*, column *x*: relative to the margins
      # and kept inside them in origin mode.
      def move_to(x : Int32, y : Int32) : Nil
        if @modes[Mode::Origin]
          y = (y + @top).clamp(@top, @bottom)
          x = (x + left).clamp(left, right)
        else
          y = y.clamp(0, rows - 1)
          x = x.clamp(0, cols - 1)
        end
        @cursor.y = y
        @cursor.x = Math.min(x, row_cols(y) - 1)
        @cursor.pending = false
        break_cluster
      end

      # Moves the cursor to column *x* of its row (HPA, CHA).
      def column_to(x : Int32) : Nil
        move_to(x, @modes[Mode::Origin] ? @cursor.y - @top : @cursor.y)
      end

      # Moves the cursor to row *y* in its column (VPA).
      def row_to(y : Int32) : Nil
        move_to(@modes[Mode::Origin] ? @cursor.x - left : @cursor.x, y)
      end

      def up(n : Int32) : Nil
        stop = @cursor.y >= @top ? @top : 0
        @cursor.y = Math.max(@cursor.y - n, stop)
        settle
      end

      def down(n : Int32) : Nil
        stop = @cursor.y <= @bottom ? @bottom : rows - 1
        @cursor.y = Math.min(@cursor.y + n, stop)
        settle
      end

      def forward(n : Int32) : Nil
        stop = @cursor.x <= right ? right : cols - 1
        @cursor.x = Math.min(@cursor.x + n, Math.min(stop, row_cols(@cursor.y) - 1))
        settle
      end

      def back(n : Int32) : Nil
        stop = @cursor.x >= left ? left : 0
        @cursor.x = Math.max(@cursor.x - n, stop)
        settle
      end

      private def settle : Nil
        @cursor.x = Math.min(@cursor.x, row_cols(@cursor.y) - 1)
        @cursor.pending = false
        break_cluster
      end

      # BS: one column left; with reverse wrap, from the left margin to the
      # end of the row above.
      def backspace : Nil
        if @cursor.pending?
          @cursor.pending = false
        elsif @cursor.x == left && @modes[Mode::ReverseWrap] && @modes[Mode::Autowrap]
          if @cursor.y > @top
            @cursor.y -= 1
            @cursor.x = right
          end
        elsif @cursor.x > 0 && @cursor.x != left
          @cursor.x -= 1
        end
        break_cluster
      end

      def carriage_return : Nil
        @cursor.x = @cursor.x < left ? 0 : left
        @cursor.pending = false
        break_cluster
      end

      # IND, LF: down a row, scrolling at the bottom margin.
      def index : Nil
        @cursor.pending = false
        if @cursor.y == @bottom
          if left <= @cursor.x <= right
            @indexing = true
            scroll_up(1)
            @indexing = false
          end
        elsif @cursor.y < rows - 1
          @cursor.y += 1
        end
        @cursor.x = Math.min(@cursor.x, row_cols(@cursor.y) - 1)
        break_cluster
      end

      # RI: up a row, scrolling at the top margin.
      def reverse_index : Nil
        @cursor.pending = false
        if @cursor.y == @top
          scroll_down(1) if left <= @cursor.x <= right
        elsif @cursor.y > 0
          @cursor.y -= 1
        end
        @cursor.x = Math.min(@cursor.x, row_cols(@cursor.y) - 1)
        break_cluster
      end

      # DECBI: left a column, scrolling the margins right at the left margin.
      def back_index : Nil
        @cursor.pending = false
        if @cursor.x == left
          shift_columns(left, n: 1, right: true) if @top <= @cursor.y <= @bottom
        elsif @cursor.x > 0
          @cursor.x -= 1
        end
        break_cluster
      end

      # DECFI: right a column, scrolling the margins left at the right margin.
      def forward_index : Nil
        @cursor.pending = false
        if @cursor.x == right
          shift_columns(left, n: 1, right: false) if @top <= @cursor.y <= @bottom
        elsif @cursor.x < cols - 1
          @cursor.x += 1
        end
        break_cluster
      end

      # ---- tabs

      def tab(n : Int32 = 1) : Nil
        stop = @cursor.x <= right ? right : cols - 1
        stop = Math.min(stop, row_cols(@cursor.y) - 1)
        n.times do
          break if @cursor.x >= stop
          @cursor.x += 1
          while @cursor.x < stop && !@tabs[@cursor.x]
            @cursor.x += 1
          end
        end
        @cursor.pending = false
        break_cluster
      end

      def back_tab(n : Int32 = 1) : Nil
        stop = @cursor.x >= left ? left : 0
        n.times do
          break if @cursor.x <= stop
          @cursor.x -= 1
          while @cursor.x > stop && !@tabs[@cursor.x]
            @cursor.x -= 1
          end
        end
        @cursor.pending = false
        break_cluster
      end

      def set_tab : Nil
        @tabs[@cursor.x] = true
      end

      def clear_tab : Nil
        @tabs[@cursor.x] = false
      end

      def clear_tabs : Nil
        @tabs.fill(false)
      end

      # Puts a tab stop every *every* columns (DECST8C, power-on).
      def reset_tabs(every : Int32 = 8) : Nil
        @tabs.each_index { |i| @tabs[i] = i > 0 && i % every == 0 }
      end

      # Returns the columns with a tab stop, from 0.
      def tab_stops : Array(Int32)
        (0...cols).select { |i| @tabs[i] }
      end

      def tab_stops=(stops : Enumerable(Int32)) : Nil
        clear_tabs
        stops.each { |i| @tabs[i] = true if 0 <= i < cols }
      end

      # ---- margins

      # DECSTBM: the top and bottom margins; moves the cursor home.
      def set_margins(top : Int32, bottom : Int32) : Nil
        bottom = Math.min(bottom, rows - 1)
        return unless 0 <= top < bottom
        @top = top
        @bottom = bottom
        move_to(0, 0)
      end

      # DECSLRM: the left and right margins; moves the cursor home.
      def set_lr_margins(left : Int32, right : Int32) : Nil
        right = Math.min(right, cols - 1)
        return unless 0 <= left < right
        @left = left
        @right = right
        move_to(0, 0)
      end

      def reset_margins : Nil
        @top = 0
        @bottom = rows - 1
        @left = 0
        @right = cols - 1
      end

      # ---- scrolling

      # SU: scrolls the scrolling region up *n* rows. A whole-screen scroll
      # sends the top rows to the history.
      def scroll_up(n : Int32 = 1) : Nil
        scroll_region_up(@top, @bottom, n)
      end

      # SD: scrolls the scrolling region down *n* rows.
      def scroll_down(n : Int32 = 1) : Nil
        scroll_region_down(@top, @bottom, n)
      end

      # Scrolls the scrolling region down *n* rows, bringing rows back from
      # the history at the top when the region is the whole screen; plain
      # `#scroll_down` otherwise or once the history runs out.
      def scroll_down_from_history(n : Int32 = 1) : Nil
        if @top == 0 && @bottom == rows - 1 && left == 0 && right == cols - 1
          n = Math.min(n, rows)
          record_span(0, rows - 1, 0, cols - 1)
          while n > 0 && @list.unscroll
            n -= 1
          end
          break_cluster
        end
        scroll_down(n) if n > 0
      end

      private def scroll_region_up(top : Int32, bot : Int32, n : Int32) : Nil
        n = Math.min(n, bot - top + 1)
        return if n <= 0
        l = left
        r = right
        record_span(top, bot, l, r)
        if top == 0 && bot == rows - 1 && l == 0 && r == cols - 1
          n.times { @list.scroll_up(blank(@list.tail)) }
          @list.damage
        elsif l == 0 && r == cols - 1
          (top..bot - n).each { |y| @list.move(y + n, y) }
          (bot - n + 1..bot).each { |y| clear_row(y) }
        else
          (top..bot - n).each { |y| copy_cells(ref(y + n), l, ref(y), l, r - l + 1) }
          (bot - n + 1..bot).each { |y| erase(y, l, r + 1) }
        end
        break_cluster
      end

      private def scroll_region_down(top : Int32, bot : Int32, n : Int32) : Nil
        n = Math.min(n, bot - top + 1)
        return if n <= 0
        l = left
        r = right
        record_span(top, bot, l, r)
        if l == 0 && r == cols - 1
          bot.downto(top + n) { |y| @list.move(y - n, y) }
          (top...top + n).each { |y| clear_row(y) }
        else
          bot.downto(top + n) { |y| copy_cells(ref(y - n), l, ref(y), l, r - l + 1) }
          (top...top + n).each { |y| erase(y, l, r + 1) }
        end
        break_cluster
      end

      # Copies *n* cells from *src* at *sx* to *dst* at *dx*, in the order
      # that survives an overlap within one row.
      private def copy_cells(src : Ref, sx : Int32, dst : Ref, dx : Int32, n : Int32) : Nil
        if src.same?(dst) && dx > sx
          (n - 1).downto(0) { |i| Page.copy(src.page, src.row, sx + i, dst.page, dst.row, dx + i) }
        else
          n.times { |i| Page.copy(src.page, src.row, sx + i, dst.page, dst.row, dx + i) }
        end
        fix_edges(dst, dx, dx + n - 1)
      end

      # Blanks wide cells cut in half at columns *x0* and *x1* of *r*.
      private def fix_edges(r : Ref, x0 : Int32, x1 : Int32) : Nil
        r.page.write(r.row, x0, Packed.blank(r[x0].style)) if r[x0].width.tail?
        if x1 < cols && r[x1].width.wide? && (x1 + 1 >= cols || !r[x1 + 1].width.tail?)
          r.page.write(r.row, x1, Packed.blank(r[x1].style))
        end
        if x1 + 1 < cols && r[x1 + 1].width.tail? && !r[x1].width.wide?
          r.page.write(r.row, x1 + 1, Packed.blank(r[x1 + 1].style))
        end
        if x0 > 0 && r[x0 - 1].width.wide? && !r[x0].width.tail?
          r.page.write(r.row, x0 - 1, Packed.blank(r[x0 - 1].style))
        end
      end

      # Shifts columns *from* up to the right margin of every row in the
      # margins one way by *n*, blanking what comes in (DECIC, DECDC, SL,
      # SR, DECBI, DECFI).
      private def shift_columns(from : Int32, n : Int32, right : Bool) : Nil
        r = self.right
        width = r - from + 1
        n = Math.min(n, width)
        (@top..@bottom).each do |y|
          row = ref(y)
          if right
            copy_cells(row, from, row, from + n, width - n) if width > n
            erase(y, from, from + n)
          else
            copy_cells(row, from + n, row, from, width - n) if width > n
            erase(y, r - n + 1, r + 1)
          end
        end
        break_cluster
      end

      # DECIC: inserts *n* blank columns at the cursor.
      def insert_columns(n : Int32) : Nil
        return unless in_margins?(@cursor.x, @cursor.y)
        shift_columns(@cursor.x, n, right: true)
      end

      # DECDC: deletes *n* columns at the cursor.
      def delete_columns(n : Int32) : Nil
        return unless in_margins?(@cursor.x, @cursor.y)
        shift_columns(@cursor.x, n, right: false)
      end

      # SL: scrolls the margins left *n* columns.
      def scroll_left(n : Int32) : Nil
        shift_columns(left, n, right: false)
      end

      # SR: scrolls the margins right *n* columns.
      def scroll_right(n : Int32) : Nil
        shift_columns(left, n, right: true)
      end

      # ---- editing

      # IL: inserts *n* blank rows at the cursor's row.
      def insert_lines(n : Int32) : Nil
        return unless in_margins?(@cursor.x, @cursor.y)
        scroll_region_down(@cursor.y, @bottom, n)
        @cursor.x = left
        @cursor.pending = false
      end

      # DL: deletes *n* rows at the cursor's row.
      def delete_lines(n : Int32) : Nil
        return unless in_margins?(@cursor.x, @cursor.y)
        scroll_region_up(@cursor.y, @bottom, n)
        @cursor.x = left
        @cursor.pending = false
      end

      private def shift_right(r : Ref, x : Int32, e : Int32, n : Int32) : Nil
        width = e - x + 1
        return if width <= 0
        n = Math.min(n, width)
        copy_cells(r, x, r, x + n, width - n) if width > n
        erase(@cursor.y, x, x + n)
      end

      # ICH: inserts *n* blank cells at the cursor.
      def insert_chars(n : Int32) : Nil
        e = @cursor.x <= right ? right : cols - 1
        return if @cursor.x < left && @modes[Mode::LeftRightMargins]
        split_wide(ref(@cursor.y), @cursor.x)
        shift_right(ref(@cursor.y), @cursor.x, e, n)
        record_row(@cursor.y)
        @cursor.pending = false
        break_cluster
      end

      # DCH: deletes *n* cells at the cursor.
      def delete_chars(n : Int32) : Nil
        e = @cursor.x <= right ? right : cols - 1
        return if @cursor.x < left && @modes[Mode::LeftRightMargins]
        r = ref(@cursor.y)
        x = @cursor.x
        width = e - x + 1
        n = Math.min(n, width)
        split_wide(r, x)
        record_row(@cursor.y)
        copy_cells(r, x + n, r, x, width - n) if width > n
        erase(@cursor.y, e - n + 1, e + 1)
        @cursor.pending = false
        break_cluster
      end

      # ECH: blanks *n* cells from the cursor.
      def erase_chars(n : Int32) : Nil
        x = @cursor.x
        erase(@cursor.y, x, Math.min(x + n, cols))
        @cursor.pending = false
        break_cluster
      end

      # Blanks columns *x0* up to *x1* of row *y*; *selective* spares
      # protected cells.
      def erase(y : Int32, x0 : Int32, x1 : Int32, selective : Bool = false) : Nil
        x0 = Math.max(x0, 0)
        x1 = Math.min(x1, cols)
        return if x0 >= x1
        r = ref(y)
        page = r.page
        b = blank(page)
        fix = !selective
        (x0...x1).each do |x|
          next if selective && r[x].protected?
          page.write(r.row, x, b)
        end
        if fix
          page.write(r.row, x0 - 1, b) if x0 > 0 && r[x0 - 1].width.wide?
          page.write(r.row, x1, b) if x1 < cols && r[x1].width.tail?
        end
        page.dirty(r.row)
      end

      # Blanks row *y* and clears its flags.
      private def clear_row(y : Int32) : Nil
        erase(y, 0, cols)
        r = ref(y)
        r.page.set_flags(r.row, RowFlags::Dirty)
      end

      # EL (DECSEL with *selective*): 0 to the end of the row, 1 from its
      # start, 2 all of it.
      def erase_line(mode : Int32, selective : Bool = false) : Nil
        y = @cursor.y
        case mode
        when 0
          erase(y, @cursor.x, cols, selective)
          r = ref(y)
          r.page.flag(r.row, RowFlags::Wrapped, false)
        when 1 then erase(y, 0, @cursor.x + 1, selective)
        when 2
          erase(y, 0, cols, selective)
          r = ref(y)
          r.page.flag(r.row, RowFlags::Wrapped, false)
        else return
        end
        @cursor.pending = false
        break_cluster
      end

      # ED (DECSED with *selective*): 0 below the cursor, 1 above it, 2 all.
      def erase_display(mode : Int32, selective : Bool = false) : Nil
        y = @cursor.y
        case mode
        when 0
          erase_line(0, selective)
          (y + 1...rows).each { |i| erase_whole(i, selective) }
        when 1
          (0...y).each { |i| erase_whole(i, selective) }
          erase_line(1, selective)
        when 2
          rows.times { |i| erase_whole(i, selective) }
          record_wipe
        else return
        end
        @cursor.pending = false
        break_cluster
      end

      # Moves the rows down to the last one holding text into the history
      # (CSI 22 J); the screen is then blank, the cursor stays.
      def scroll_out : Nil
        n = rows
        while n > 0 && row_text(n - 1).blank?
          n -= 1
        end
        n.times { @list.scroll_up(blank(@list.tail)) }
        @list.damage
        record_wipe
        @cursor.pending = false
        break_cluster
      end

      private def erase_whole(y : Int32, selective : Bool) : Nil
        if selective
          erase(y, 0, cols, true)
        else
          clear_row(y)
        end
      end

      # DECALN: fills the screen with E, resets the margins and line sizes
      # and moves the cursor home.
      def align_test : Nil
        record_wipe
        reset_margins
        rows.times do |y|
          clear_row(y)
          r = ref(y)
          cols.times { |x| r.page.write(r.row, x, Packed.new('E'.ord.to_u32, 0_u16)) }
        end
        @cursor.pen = Style::DEFAULT
        @pen_page = nil
        move_to(0, 0)
      end

      # DECDWL, DECDHL, DECSWL: the size of the cursor's row.
      def line_size=(size : RowFlags) : RowFlags
        r = ref(@cursor.y)
        r.page.set_flags(r.row, (r.flags & ~RowFlags::SIZE) | size | RowFlags::Dirty)
        unless size.none?
          half = Math.max(cols // 2, 1)
          erase(@cursor.y, half, cols)
          @cursor.x = Math.min(@cursor.x, half - 1)
        end
        size
      end

      # ---- rectangles

      # Yields row *y* and the columns of the area from *t*, *l* to *b*, *r*:
      # a rectangle, or with *stream*, the text from the first to the last
      # cell (DECSACE).
      private def each_span(t : Int32, l : Int32, b : Int32, r : Int32, stream : Bool, & : Int32, Int32, Int32 ->) : Nil
        (t..b).each do |y|
          if stream && t != b
            x0 = y == t ? l : 0
            x1 = y == b ? r : cols - 1
            yield y, x0, x1
          else
            yield y, l, r
          end
        end
      end

      # DECFRA: fills the rectangle with *rune* in the pen's style.
      def fill_rect(rune : UInt32, t : Int32, l : Int32, b : Int32, r : Int32) : Nil
        (t..b).each do |y|
          row = ref(y)
          id = pen_id(row.page)
          (l..r).each { |x| row.page.write(row.row, x, Packed.new(rune, id, Width::Narrow, row[x].protected?)) }
          fix_edges(row, l, r)
        end
      end

      # DECERA (DECSERA with *selective*): blanks the rectangle.
      def erase_rect(t : Int32, l : Int32, b : Int32, r : Int32, selective : Bool = false) : Nil
        (t..b).each { |y| erase(y, l, r + 1, selective) }
      end

      # DECCRA: copies the rectangle of *src* to *dt*, *dl* of this screen,
      # cut to its size.
      def copy_rect(src : Screen, t : Int32, l : Int32, b : Int32, r : Int32, dt : Int32, dl : Int32) : Nil
        h = Math.min(b - t + 1, rows - dt)
        w = Math.min(r - l + 1, cols - dl)
        return if h <= 0 || w <= 0
        # Through a scratch page, as the areas may overlap.
        scratch = Page.new(w, h)
        h.times do |i|
          s = src.ref(t + i)
          sr = scratch.add_row
          w.times { |j| Page.copy(s.page, s.row, l + j, scratch, sr, j) }
        end
        h.times do |i|
          d = ref(dt + i)
          w.times { |j| Page.copy(scratch, i, j, d.page, d.row, dl + j) }
          fix_edges(d, dl, dl + w - 1)
        end
      end

      # DECCARA, DECRARA: changes the attributes of the area: *set* turns
      # flags on, *clear* off, *flip* reverses them.
      def change_attrs(t : Int32, l : Int32, b : Int32, r : Int32, set : Attr, clear : Attr, flip : Attr,
                       stream : Bool, fg : UInt32? = nil, bg : UInt32? = nil) : Nil
        each_span(t, l, b, r, stream) do |y, x0, x1|
          row = ref(y)
          page = row.page
          (x0..Math.min(x1, cols - 1)).each do |x|
            cell = row[x]
            style = page.styles[cell.style]
            attr = ((style.attr | set) & ~clear) ^ flip
            changed = style.copy_with(attr: attr, fg: fg || style.fg, bg: bg || style.bg)
            page.restyle(row.row, x, changed.default? ? 0_u16 : page.styles.intern(changed))
          end
        end
      end

      # ---- cursor saving

      # DECSC.
      def save_cursor : Nil
        c = @cursor
        c.origin = @modes[Mode::Origin]
        @saved = c
      end

      # Forgets the saved cursor: DECRC then goes home with defaults.
      def forget_saved_cursor : Nil
        @saved = nil
      end

      # DECRC: back to the saved cursor, or home with defaults.
      def restore_cursor : Nil
        c = @saved || Cursor.new
        @modes[Mode::Origin] = c.origin?
        c.x = c.x.clamp(0, cols - 1)
        c.y = c.y.clamp(0, rows - 1)
        @cursor = c
        @pen_page = nil
        break_cluster
      end

      # ---- whole screen

      # Clears the screen, the history, the margins, tabs and cursor.
      def reset : Nil
        reset_margins
        reset_tabs
        @cursor = Cursor.new
        @saved = nil
        @pen_page = nil
        @list.clear_history
        rows.times { |y| clear_row(y) }
        break_cluster
      end

      # Clears the history.
      def clear_history : Nil
        @list.clear_history
        @pen_page = nil
        record_wipe
      end

      # Changes the size, rewrapping the text with *reflow*.
      def resize(cols : Int32, rows : Int32, reflow : Bool) : Nil
        return if cols == self.cols && rows == self.rows
        pin = @list.pin(@cursor.x, @cursor.y)
        @list.resize(cols, rows, pin, reflow)
        y = @list.index(pin.ref) - @list.active_top
        @list.untrack(pin)
        @cursor.y = y.clamp(0, rows - 1)
        @cursor.x = pin.col.clamp(0, cols - 1)
        @cursor.pending = false
        old = @tabs.size
        @tabs = Array(Bool).new(cols) { |i| i < old ? @tabs[i] : i % 8 == 0 && i > 0 }
        reset_margins
        if s = @saved
          s.x = s.x.clamp(0, cols - 1)
          s.y = s.y.clamp(0, rows - 1)
          @saved = s
        end
        @pen_page = nil
        @list.damage
        break_cluster
      end

      # Marks every row changed.
      def damage : Nil
        @list.damage
      end

      # ---- shell integration and text sizing

      # Sets *flag* on the cursor's row.
      def mark(flag : RowFlags) : Nil
        r = ref(@cursor.y)
        r.page.flag(r.row, flag, true)
      end

      # Marks the prompt the cursor's command ran from as failed.
      def mark_failed : Nil
        ref = ref(@cursor.y)
        1000.times do
          if ref.flags.prompt?
            ref.page.flag(ref.row, RowFlags::Failed, true)
            return
          end
          ref = @list.offset(ref, -1) || return
        end
      end

      # Prints *text* as one block of a text sizing command (OSC 66): *m*
      # without its place, which each cell of the block gets.
      def print_sized(text : String, m : MultiCell) : Nil
        scale = m.scale.to_i
        w = (m.width > 0 ? m.width.to_i : UnicodeWidth.of(text, @placer.policy)) * scale
        return if w <= 0
        w = Math.min(w, cols)
        scale = Math.min(scale, @bottom - @top + 1)
        wrap if @cursor.pending? && @modes[Mode::Autowrap]
        @cursor.pending = false
        if @cursor.x + w - 1 > edge
          if @modes[Mode::Autowrap]
            wrap
          else
            @cursor.x = Math.max(edge - w + 1, 0)
          end
        end
        while @cursor.y + scale - 1 > @bottom
          scroll_up(1)
          @cursor.y -= 1
        end
        x = @cursor.x
        first = text.each_char.first.ord.to_u32
        cluster = text.size > 1 ? text : nil
        scale.times do |dy|
          r = ref(@cursor.y + dy)
          split_wide(r, x)
          split_wide(r, x + w - 1)
          id, link = pen_ids(r.page)
          w.times do |dx|
            rune = dx == 0 && dy == 0 ? first : 0_u32
            r.page.write(r.row, x + dx, Packed.new(rune, id, Width::Narrow, @cursor.guarded?, link))
            r.page.set_multi(r.row, x + dx, m.copy_with(cols: w.to_u8, dx: dx.to_u8, dy: dy.to_u8))
          end
          r.page.set_cluster(r.row, x, cluster) if cluster && dy == 0
        end
        if x + w > edge
          @cursor.x = edge
          @cursor.pending = true
        else
          @cursor.x = x + w
        end
        break_cluster
      end

      # ---- reading

      # Returns the text of row *y*, trailing blanks dropped. Rows count
      # from the top of the active area; negative rows are history.
      def row_text(y : Int32) : String
        r = read_ref(y)
        String.build do |io|
          cols.times do |x|
            cell = r[x]
            next if cell.width.tail? || cell.width.head?
            if text = r.page.cluster(r.row, x)
              io << text
            else
              io << (cell.blank? ? ' ' : cell.rune.unsafe_chr)
            end
          end
        end.rstrip
      end

      # Returns the cell at *x*, *y*; rows count as in `#row_text`.
      def cell(x : Int32, y : Int32) : TermUtil::Cell
        raise IndexError.new unless 0 <= x < cols
        Screen.cell(read_ref(y), x)
      end

      # Returns row *y* of the active area, or of the history when negative.
      private def read_ref(y : Int32) : Ref
        return @list[y] if 0 <= y < rows
        i = @list.active_top + y
        raise IndexError.new unless y < 0 && i >= @list.first_shown
        @list.at(i)
      end

      # Returns the cell at column *x* of *r* in the shared cell form.
      def self.cell(r : Ref, x : Int32) : TermUtil::Cell
        packed = r[x]
        style = r.page.styles[packed.style]
        attr = style.attr
        attr |= Attr::Wide if packed.width.wide?
        attr |= Attr::Wdummy if packed.width.tail?
        attr |= Attr::Protected if packed.protected?
        attr |= Attr::Wrap if x == r.page.cols - 1 && r.flags.wrapped?
        link = packed.link == 0 ? nil : r.page.links[packed.link]
        TermUtil::Cell.new(packed.rune, attr, style.fg, style.bg, r.page.cluster(r.row, x), ul_color: style.ul,
          overline: style.overline, link: link, multicell: r.page.multi(r.row, x))
      end
    end
  end
end
