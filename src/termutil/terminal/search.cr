class TermUtil::Terminal
  # A logical line: the rows the text wrapped over, its text and where
  # each character of the text sits (byte offset to row index and column).
  private record Line, first : Int32, text : String, offsets : Array(Int32), places : Array({Int32, Int32}) do
    # The row index and column of the character at byte *offset*.
    def place(offset : Int32) : {Int32, Int32}
      i = offsets.bsearch_index { |o| o > offset } || offsets.size
      places[Math.max(i - 1, 0)]
    end
  end

  # The current match: list, first and last row index and column.
  @match : {PageList, Pin, Pin}? = nil

  # Returns the pattern searched for, nil when not searching.
  getter search_pattern : Regex? = nil

  # Searches the history and screen for *query* from the bottom up and
  # scrolls the view to the nearest match. A `String` matches literally,
  # ignoring case unless it has capitals. Returns whether it found one.
  def search(query : String | Regex) : Bool
    clear_search
    pattern = case query
              when Regex then query
              else
                return false if query.empty?
                opts = query.each_char.any?(&.uppercase?) ? Regex::Options::None : Regex::Options::IGNORE_CASE
                Regex.new(Regex.escape(query), opts)
              end
    @search_pattern = pattern
    list = shown_screen.list
    found = find(list, list.total - 1, list.cols, backward: true)
    damage
    found
  end

  # Moves to the next match up (*backward*) or down; returns whether there
  # was one.
  def search_next(backward : Bool = true) : Bool
    return false unless @search_pattern
    list = shown_screen.list
    if m = @match
      from = backward ? m[1] : m[2]
      i = list.index(from.ref)
      c = backward ? from.col : from.col + 1
    else
      i = backward ? list.total - 1 : list.first_shown
      c = backward ? list.cols : 0
    end
    found = find(list, i, c, backward)
    damage
    found
  end

  # Ends the search.
  def clear_search : Nil
    if m = @match
      m[0].untrack(m[1])
      m[0].untrack(m[2])
    end
    @match = nil
    damage if @search_pattern
    @search_pattern = nil
  end

  # :nodoc:
  # The matches on *ref* (a row of the view): first and last column and
  # whether it is the current match.
  def search_spans(ref : Ref) : Array({Int32, Int32, Bool})
    spans = [] of {Int32, Int32, Bool}
    return spans unless pattern = @search_pattern
    list = shown_screen.list
    line = line_at(list, list.index(ref))
    row = list.index(ref)
    current = current_match(list)
    each_match(line, pattern) do |b, e|
      si, sc = line.place(b)
      ei, ec = line.place(e)
      next unless si <= row <= ei
      spans << {si == row ? sc : 0, ei == row ? ec : list.cols - 1, current == {si, sc, ei, ec}}
    end
    spans
  end

  private def current_match(list : PageList) : {Int32, Int32, Int32, Int32}?
    return nil unless (m = @match) && m[0].same?(list)
    {list.index(m[1].ref), m[1].col, list.index(m[2].ref), m[2].col}
  end

  # Yields the byte range (first and last byte of the last character) of
  # each match in *line*.
  private def each_match(line : Line, pattern : Regex, & : Int32, Int32 ->) : Nil
    pos = 0
    text = line.text
    while pos <= text.bytesize && (md = pattern.match_at_byte_index(text, pos))
      b = md.byte_begin(0)
      e = md.byte_end(0)
      if e > b
        last = e - 1
        while last > b && (text.byte_at(last) & 0xc0) == 0x80
          last -= 1
        end
        yield b, last
        pos = e
      else
        pos = e + 1
      end
    end
  end

  # Finds the match nearest before (*backward*) or after row index *i*,
  # column *c*, makes it current and shows it.
  private def find(list : PageList, i : Int32, c : Int32, backward : Bool) : Bool
    pattern = @search_pattern || return false
    i = i.clamp(list.first_shown, list.total - 1)
    line = line_at(list, i)
    loop do
      best = nil
      each_match(line, pattern) do |b, e|
        si, sc = line.place(b)
        ei, ec = line.place(e)
        if backward
          best = {si, sc, ei, ec} if {si, sc} < {i, c}
        else
          if {si, sc} >= {i, c}
            best ||= {si, sc, ei, ec}
          end
        end
      end
      if best
        show_match(list, *best)
        return true
      end
      if backward
        prev = line.first - 1
        return false if prev < list.first_shown
        line = line_at(list, prev)
        i = list.total
      else
        nxt = line.first + line_rows(list, line.first)
        return false if nxt >= list.total
        line = line_at(list, nxt)
        i = -1
      end
    end
  end

  private def show_match(list : PageList, si : Int32, sc : Int32, ei : Int32, ec : Int32) : Nil
    if m = @match
      m[0].untrack(m[1])
      m[0].untrack(m[2])
    end
    a = list.at(si)
    b = list.at(ei)
    @match = {list, list.track(Pin.new(a.page, a.row, sc)), list.track(Pin.new(b.page, b.row, ec))}
    top = view_top
    if si < top || si >= top + list.rows
      target = (si - list.rows // 2).clamp(list.first_shown, list.active_top)
      scroll_view(top - target)
    end
  end

  # The rows of the logical line starting at row index *first*.
  private def line_rows(list : PageList, first : Int32) : Int32
    n = 1
    ref = list.at(first)
    while ref.flags.wrapped? && (nxt = list.offset(ref, 1))
      ref = nxt
      n += 1
    end
    n
  end

  # The logical line holding row index *i*.
  private def line_at(list : PageList, i : Int32) : Line
    ref = list.at(i)
    while ref.flags.continued? && (prev = list.offset(ref, -1)) && list.index(prev) >= list.first_shown
      ref = prev
    end
    first = list.index(ref)
    offsets = [] of Int32
    places = [] of {Int32, Int32}
    io = IO::Memory.new
    index = first
    loop do
      list.cols.times do |x|
        cell = ref[x]
        next if cell.width.tail? || cell.width.head?
        offsets << io.pos.to_i32
        places << {index, x}
        if t = ref.page.cluster(ref.row, x)
          io << t
        else
          io << (cell.blank? ? ' ' : cell.rune.unsafe_chr)
        end
      end
      break unless ref.flags.wrapped?
      ref = list.offset(ref, 1) || break
      index += 1
    end
    Line.new(first, io.to_s, offsets, places)
  end
end
