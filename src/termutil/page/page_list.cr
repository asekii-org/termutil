require "./page"

module TermUtil
  class Terminal
    # :nodoc:
    # A row of a page.
    record Ref, page : Page, row : Int32 do
      def flags : RowFlags
        page.flags(row)
      end

      def cells : Slice(Packed)
        page.row(row)
      end

      def [](col : Int32) : Packed
        page[row, col]
      end

      def same?(other : Ref) : Bool
        page.same?(other.page) && row == other.row
      end
    end

    # :nodoc:
    # A position in a `PageList` that the list keeps on its cell through
    # scrolling, trimming and resizing, once `PageList#track`ed.
    class Pin
      property page : Page
      property row : Int32
      property col : Int32

      def initialize(@page : Page, @row : Int32, @col : Int32)
      end

      def ref : Ref
        Ref.new(@page, @row)
      end
    end

    # :nodoc:
    # The rows of a screen: its history followed by its active area (the
    # last `#rows` rows) in a list of pages. Scrolling the whole screen up
    # adds a row; the oldest pages go once the history passes its limit.
    class PageList
      # Pages near the end that stay uncompressed.
      private WARM = 3
      # Older pages that may stay uncompressed until `#compact`: 16 MiB of
      # cells.
      private LOOSE = 128

      getter cols : Int32
      getter rows : Int32
      getter history_limit : Int32
      getter head : Page
      getter tail : Page
      # Rows in all pages.
      getter total = 0
      @pins = [] of Pin
      # The rows of the active area, top first.
      @active = [] of Ref
      @pool = CellPool.new

      def initialize(@cols : Int32, @rows : Int32, @history_limit : Int32 = 0)
        @head = @tail = Page.new(@cols, pool: @pool)
        @rows.times { append }
        refresh
      end

      # Rows of history that can be shown.
      def history : Int32
        Math.min(@total - @rows, @history_limit)
      end

      # Returns active row *y*.
      @[AlwaysInline]
      def [](y : Int32) : Ref
        @active.unsafe_fetch(y)
      end

      # Yields each page, oldest first.
      def each_page(& : Page ->) : Nil
        page = @head
        while page
          yield page
          page = page.next
        end
      end

      # Returns the row *n* rows after *ref* (before, when negative), nil
      # past either end.
      def offset(ref : Ref, n : Int32) : Ref?
        page = ref.page
        row = ref.row + n
        while row >= page.size
          row -= page.size
          page = page.next || return nil
        end
        while row < 0
          page = page.prev || return nil
          row += page.size
        end
        Ref.new(page, row)
      end

      # Returns the index of *ref* counted from the first row.
      def index(ref : Ref) : Int32
        n = ref.row
        page = ref.page.prev
        while page
          n += page.size
          page = page.prev
        end
        n
      end

      # Returns the row at *index* from the first row.
      def at(index : Int32) : Ref
        offset(Ref.new(@head, 0), index) || raise IndexError.new
      end

      # Index of the first row of history that shows.
      def first_shown : Int32
        @total - @rows - history
      end

      # Index of the active area's top row.
      def active_top : Int32
        @total - @rows
      end

      # Keeps *pin* on its cell from now on.
      def track(pin : Pin) : Pin
        @pins << pin
        pin
      end

      def untrack(pin : Pin) : Nil
        @pins.delete(pin)
      end

      # A tracked pin on active row *y*, column *x*.
      def pin(x : Int32, y : Int32) : Pin
        ref = self[y]
        track(Pin.new(ref.page, ref.row, x))
      end

      # Scrolls the whole active area up one row: the top row goes to the
      # history and a blank row of *blank* comes in at the bottom.
      def scroll_up(blank : Packed) : Nil
        ref = append
        ref.page.clear(ref.row, 0, @cols, blank) unless blank.style == 0
        @active.shift
        @active << ref
        trim
      end

      # Scrolls the whole active area down one row: the bottom row is
      # dropped and the newest history row comes back at the top. Returns
      # false, changing nothing, when there is no history.
      def unscroll : Bool
        return false unless history > 0
        last = Ref.new(@tail, @tail.size - 1)
        above = offset(last, -1) || return false
        @pins.each do |pin|
          next unless pin.page.same?(last.page) && pin.row == last.row
          pin.page = above.page
          pin.row = above.row
        end
        remove_last
        refresh
        damage
        true
      end

      # Marks every active row changed.
      def damage : Nil
        @active.each { |r| r.page.dirty(r.row) }
      end

      # Drops the history.
      def clear_history : Nil
        fresh = Page.new(@cols, pool: @pool)
        pages = [fresh]
        moved = Hash({Page, Int32}, Ref).new(initial_capacity: @active.size)
        @active.each do |src|
          page = pages.last
          if page.full?
            page = Page.new(@cols, pool: @pool)
            pages.last.next = page
            page.prev = pages.last
            pages << page
          end
          r = page.add_row
          copy_row(src, Ref.new(page, r), @cols)
          moved[{src.page, src.row}] = Ref.new(page, r)
        end
        @pins.each do |pin|
          if to = moved[{pin.page, pin.row}]?
            pin.page = to.page
            pin.row = to.row
          else
            pin.page = fresh
            pin.row = 0
            pin.col = 0
          end
        end
        @head = fresh
        @tail = pages.last
        @total = @rows
        refresh
      end

      # Copies row *src* to *dst* (both *cols* wide or more), flags included.
      def copy_row(src : Ref, dst : Ref, cols : Int32) : Nil
        cols.times { |c| Page.copy(src.page, src.row, c, dst.page, dst.row, c) }
        dst.page.set_flags(dst.row, src.flags | RowFlags::Dirty)
      end

      # Moves active row *from* to active row *to*: swaps them within a
      # page, else copies (leaving *from* as it was).
      def move(from : Int32, to : Int32) : Nil
        a = self[from]
        b = self[to]
        if a.page.same?(b.page)
          a.page.swap(a.row, b.row)
        else
          copy_row(a, b, @cols)
        end
      end

      # Changes the size to *cols* x *rows*, keeping *cursor* on its cell.
      # With *reflow*, rows the text wrapped over are joined and wrapped
      # again at the new width.
      def resize(cols : Int32, rows : Int32, cursor : Pin, reflow : Bool) : Nil
        rewrite(cols, reflow, cursor) unless cols == @cols
        # Rows older than the history that may show stay out of the active area.
        hidden = Math.max(@total - @rows - @history_limit, 0)
        @rows = rows
        # Rows below the cursor go first: blank ones only when the history
        # keeps what goes past the top, any without history.
        drop_below(cursor, @total - hidden - rows, @history_limit > 0) if @total - hidden > rows
        while @total - hidden < rows
          append
        end
        refresh
        trim
      end

      # Removes up to *n* rows from the end, none at or above *cursor*;
      # with *blank_only*, stops at a row with text.
      private def drop_below(cursor : Pin, n : Int32, blank_only : Bool) : Nil
        keep = index(cursor.ref)
        while n > 0 && @total - 1 > keep && @total > @rows
          last = Ref.new(@tail, @tail.size - 1)
          break if blank_only && !blank_row?(last)
          remove_last
          n -= 1
        end
      end

      private def blank_row?(ref : Ref) : Bool
        ref.cells.all? { |c| c.blank? && c.style == 0 }
      end

      private def remove_last : Nil
        @tail.drop_rows(1)
        @total -= 1
        if @tail.empty? && (prev = @tail.prev)
          prev.next = nil
          @tail = prev
        end
      end

      # Builds the pages anew at *cols* columns.
      private def rewrite(cols : Int32, reflow : Bool, cursor : Pin) : Nil
        writer = Writer.new(cols, @pool)
        moves = {} of Pin => {Page, Int32, Int32}
        line = [] of {Ref, Int32}
        ref = Ref.new(@head, 0)
        loop do
          if reflow
            line.clear
            first = ref
            marks = RowFlags::None
            loop do
              marks |= ref.flags & RowFlags::MARKS
              wrapped = ref.flags.wrapped?
              n = @cols
              # A wide cell that went on to the next row left a spacer.
              n -= 1 if wrapped && ref[@cols - 1].width.head?
              n.times { |c| line << {ref, c} }
              break unless wrapped
              ref = offset(ref, 1) || break
            end
            unless ref.flags.wrapped?
              keep = 0
              line.each_with_index do |(r, c), i|
                keep = i + 1 unless r[c].blank? && r[c].style == 0
              end
              @pins.each do |pin|
                line.each_with_index { |(r, c), i| keep = Math.max(keep, i + 1) if pin.page.same?(r.page) && pin.row == r.row && pin.col == c }
              end
              line.delete_at(keep..) if keep < line.size
            end
            writer.line(first.flags | marks) do
              line.each { |(r, c)| writer.put(r, c, @pins, moves) }
            end
            last_pins(ref, moves, writer)
          else
            writer.line(ref.flags & ~(RowFlags::Wrapped | RowFlags::Continued)) do
              Math.min(@cols, cols).times do |c|
                cell = ref[c]
                if c == cols - 1 && cell.width.wide?
                  writer.blank
                else
                  writer.put(ref, c, @pins, moves)
                end
              end
            end
            last_pins(ref, moves, writer)
          end
          ref = offset(ref, 1) || break
        end
        @pins.each do |pin|
          if to = moves[pin]?
            pin.page, pin.row, pin.col = to
          else
            pin.page = writer.head
            pin.row = 0
            pin.col = 0
          end
        end
        @cols = cols
        @head = writer.head
        @tail = writer.tail
        @total = writer.total
      end

      # Moves the pins past the copied cells of the row *ref* (beyond the
      # text) to the end of the row the writer is on.
      private def last_pins(ref : Ref, moves : Hash(Pin, {Page, Int32, Int32}), writer : Writer) : Nil
        @pins.each do |pin|
          next if moves.has_key?(pin)
          next unless pin.page.same?(ref.page) && pin.row == ref.row
          moves[pin] = writer.position(pin.col)
        end
      end

      # Adds a blank row at the end and returns it.
      private def append : Ref
        if @tail.full?
          page = Page.new(@cols, pool: @pool)
          page.prev = @tail
          @tail.next = page
          @tail = page
          cool
        end
        r = @tail.add_row
        @total += 1
        Ref.new(@tail, r)
      end

      # Compresses every page older than both the last `WARM` and the
      # screen's, which output leaves uncompressed up to `LOOSE` of them.
      def compact : Nil
        cool(0)
      end

      # Compresses the pages older than both the last `WARM` and the
      # screen's, except the *loose* newest of them. Output that floods a
      # history no larger than `LOOSE` pages so compresses none of the
      # pages it soon drops again; `#compact` compresses them later.
      private def cool(loose : Int32 = LOOSE) : Nil
        top = @active.first?.try(&.page)
        page = @tail
        n = 0
        on_screen = !top.nil?
        while page && (n < WARM || on_screen)
          on_screen = false if page.same?(top)
          page = page.prev
          n += 1
        end
        n = 0
        while page && n < loose && !page.frozen?
          page = page.prev
          n += 1
        end
        while page && !page.frozen?
          page.freeze
          page = page.prev
        end
      end

      # Drops the oldest pages beyond the history limit.
      private def trim : Nil
        while !@head.same?(@tail) && @total - @rows - @head.size >= @history_limit
          old = @head
          @total -= old.size
          nxt = old.next.not_nil!
          nxt.prev = nil
          @head = nxt
          @pins.each do |pin|
            next unless pin.page.same?(old)
            pin.page = nxt
            pin.row = 0
            pin.col = 0
          end
          old.release
        end
      end

      private def refresh : Nil
        @active.clear
        ref = at(@total - @rows)
        @rows.times do |i|
          @active << ref
          ref = offset(ref, 1) || break if i < @rows - 1
        end
      end

      # Fills new pages row by row for `#rewrite`.
      private class Writer
        getter head : Page
        getter tail : Page
        getter total = 0
        @row = -1
        @col = 0
        @flags = RowFlags::None
        @marks = RowFlags::None

        def initialize(@cols : Int32, @pool : CellPool)
          @head = @tail = Page.new(@cols, pool: @pool)
        end

        # Starts a logical line with the size flags of *flags*, and its
        # marks on the first row, yields to fill it and ends it.
        def line(flags : RowFlags, &) : Nil
          @flags = flags & RowFlags::SIZE
          @marks = flags & RowFlags::MARKS
          new_row(false)
          yield
        end

        private def new_row(continued : Bool) : Nil
          if @tail.full?
            page = Page.new(@cols, pool: @pool)
            page.prev = @tail
            @tail.next = page
            @tail = page
          end
          @row = @tail.add_row
          flags = @flags | RowFlags::Dirty
          flags |= continued ? RowFlags::Continued : @marks
          @tail.set_flags(@row, flags)
          @total += 1
          @col = 0
        end

        private def wrap : Nil
          @tail.flag(@row, RowFlags::Wrapped, true)
          new_row(true)
        end

        # Copies the cell at *ref*, *c*, wrapping first when it does not
        # fit, and moves the pins on it.
        def put(ref : Ref, c : Int32, pins : Array(Pin), moves : Hash(Pin, {Page, Int32, Int32})) : Nil
          cell = ref[c]
          wrap if @col >= @cols
          if cell.width.wide? && @col == @cols - 1 && @cols > 1
            @tail.write(@row, @col, Packed.new(0_u32, 0_u16, Width::Head))
            wrap
          end
          Page.copy(ref.page, ref.row, c, @tail, @row, @col)
          pins.each do |pin|
            moves[pin] = {@tail, @row, @col} if pin.page.same?(ref.page) && pin.row == ref.row && pin.col == c
          end
          @col += 1
        end

        # Writes a blank cell.
        def blank : Nil
          @tail.write(@row, @col, Packed::EMPTY)
          @col += 1
        end

        # The place of column *col* past the text on the current row.
        def position(col : Int32) : {Page, Int32, Int32}
          {@tail, @row, Math.min(col, @cols - 1)}
        end
      end
    end
  end
end
