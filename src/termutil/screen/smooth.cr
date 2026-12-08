module TermUtil
  class Terminal
    # :nodoc:
    # What a screen did since smooth scroll regions last looked: the spans
    # of rows it scrolled (top, bottom, left, right), the rows whose cells
    # it shifted sideways, whether it wiped everything and how many rows a
    # line feed pushed into the history.
    class SmoothEdits
      getter spans = [] of {Int32, Int32, Int32, Int32}
      getter rows = [] of Int32
      property? wiped = false
      property pushed = 0

      def span(top : Int32, bottom : Int32, left : Int32, right : Int32) : Nil
        s = {top, bottom, left, right}
        @spans << s unless @spans.includes?(s)
      end

      def row(y : Int32) : Nil
        @rows << y unless @rows.includes?(y)
      end

      def clear : Nil
        @spans.clear
        @rows.clear
        @wiped = false
        @pushed = 0
      end

      def empty? : Bool
        @spans.empty? && @rows.empty? && !@wiped && @pushed == 0
      end
    end

    class Screen
      # :nodoc:
      # Where scrolling and editing are recorded while smooth scroll
      # regions are defined on this screen.
      property smooth_edits : SmoothEdits? = nil
      # A line feed scrolling the whole screen is in progress.
      @indexing = false

      # :nodoc:
      # Copies line *at* (a row of a vertical rectangle, a column of a
      # horizontal one) of the rectangle *x*, *y*, *w*, *h* into a one-row
      # page.
      def save_line(vertical : Bool, x : Int32, y : Int32, w : Int32, h : Int32, at : Int32) : Page
        page = Page.new(vertical ? w : h, 1)
        page.add_row
        if vertical
          src = ref(at)
          w.times { |c| Page.copy(src.page, src.row, x + c, page, 0, c) }
        else
          h.times do |i|
            src = ref(y + i)
            Page.copy(src.page, src.row, at, page, 0, i)
          end
        end
        page
      end

      # :nodoc:
      # Writes *line* (blank when nil) to line *at* of the rectangle.
      def load_line(vertical : Bool, x : Int32, y : Int32, w : Int32, h : Int32, at : Int32, line : Page?) : Nil
        if vertical
          unless line
            erase(at, x, x + w)
            return
          end
          dst = ref(at)
          w.times { |c| Page.copy(line, 0, c, dst.page, dst.row, x + c) }
          fix_edges(dst, x, x + w - 1)
          dst.page.dirty(dst.row)
        else
          h.times do |i|
            if line
              dst = ref(y + i)
              Page.copy(line, 0, i, dst.page, dst.row, at)
              fix_edges(dst, at, at)
              dst.page.dirty(dst.row)
            else
              erase(y + i, at, at + 1)
            end
          end
        end
      end

      # :nodoc:
      # Moves the cells of the rectangle one line up (left when not
      # *vertical*), or down (right) when not *forward*; the line that
      # comes in keeps what was there.
      def shift_line(vertical : Bool, x : Int32, y : Int32, w : Int32, h : Int32, forward : Bool) : Nil
        if vertical
          return if h < 2
          if forward
            (y...y + h - 1).each { |r| move_cells(r + 1, r, x, w) }
          else
            (y + h - 1).downto(y + 1) { |r| move_cells(r - 1, r, x, w) }
          end
        else
          return if w < 2
          h.times do |i|
            r = ref(y + i)
            if forward
              copy_cells(r, x + 1, r, x, w - 1)
            else
              copy_cells(r, x, r, x + 1, w - 1)
            end
            r.page.dirty(r.row)
          end
        end
        break_cluster
      end

      private def move_cells(from : Int32, to : Int32, x : Int32, w : Int32) : Nil
        if x == 0 && w == cols
          @list.move(from, to)
        else
          copy_cells(ref(from), x, ref(to), x, w)
          ref(to).page.dirty(ref(to).row)
        end
      end

      # :nodoc:
      # Scrolls rows 0...*h* up one into the history, leaving the rows
      # below them in place; the bottom row of the span comes in blank.
      def push_history(h : Int32) : Nil
        keep = keep_rows(h)
        @list.scroll_up(blank(@list.tail))
        put_rows(keep, h)
        @list.damage
      end

      # :nodoc:
      # Brings the newest history row back on top of rows 0...*h*, leaving
      # the rows below them in place; the bottom row of the span is
      # dropped. Returns false when there is no history.
      def pull_history(h : Int32) : Bool
        return false unless @list.history > 0
        keep = keep_rows(h)
        return false unless @list.unscroll
        put_rows(keep, h)
        true
      end

      private def keep_rows(h : Int32) : Page?
        return if h >= rows
        page = Page.new(cols, rows - h)
        (h...rows).each { |y| @list.copy_row(ref(y), Ref.new(page, page.add_row), cols) }
        page
      end

      private def put_rows(page : Page?, h : Int32) : Nil
        return unless page
        (h...rows).each_with_index { |y, i| @list.copy_row(Ref.new(page, i), ref(y), cols) }
      end

      private def record_span(top : Int32, bottom : Int32, l : Int32, r : Int32) : Nil
        return unless e = @smooth_edits
        if @indexing && top == 0 && bottom == rows - 1 && l == 0 && r == cols - 1
          e.pushed += 1
        else
          e.span(top, bottom, l, r)
        end
      end

      private def record_row(y : Int32) : Nil
        @smooth_edits.try &.row(y)
      end

      private def record_wipe : Nil
        @smooth_edits.try &.wiped = true
      end
    end
  end
end
