class TermUtil::Terminal
  # How a selection grows from where it started.
  enum SelectionKind
    # Character by character.
    Chars
    # Whole words.
    Words
    # Whole lines, wrapped lines as one.
    Lines
    # A rectangle of columns.
    Block
  end

  @sel_anchor : Pin? = nil
  @sel_head : Pin? = nil
  @sel_kind = SelectionKind::Chars
  @sel_list : PageList? = nil

  # Starts a selection of *kind* at column *col*, row *row* of the view.
  def select(col : Int32, row : Int32, kind : SelectionKind = SelectionKind::Chars) : Nil
    clear_selection
    list = shown_screen.list
    ref = view_ref(row)
    col = col.clamp(0, list.cols - 1)
    @sel_list = list
    @sel_kind = kind
    @sel_anchor = list.track(Pin.new(ref.page, ref.row, col))
    @sel_head = list.track(Pin.new(ref.page, ref.row, col))
    damage
  end

  # Moves the selection's end to column *col*, row *row* of the view
  # (rows past either edge are clamped).
  def extend_selection(col : Int32, row : Int32) : Nil
    return unless (head = @sel_head) && (list = @sel_list)
    return unless list.same?(shown_screen.list)
    ref = view_ref(row.clamp(0, list.rows - 1))
    head.page = ref.page
    head.row = ref.row
    head.col = col.clamp(0, list.cols - 1)
    damage
  end

  # Selects the whole history and screen.
  def select_all : Nil
    clear_selection
    list = shown_screen.list
    first = list.at(list.first_shown)
    last = list[list.rows - 1]
    @sel_list = list
    @sel_kind = SelectionKind::Chars
    @sel_anchor = list.track(Pin.new(first.page, first.row, 0))
    @sel_head = list.track(Pin.new(last.page, last.row, list.cols - 1))
    damage
  end

  # Drops the selection.
  def clear_selection : Nil
    if list = @sel_list
      @sel_anchor.try { |p| list.untrack(p) }
      @sel_head.try { |p| list.untrack(p) }
      damage
    end
    @sel_anchor = @sel_head = nil
    @sel_list = nil
  end

  # Returns whether something is selected.
  def selection? : Bool
    !@sel_anchor.nil?
  end

  # Returns the selected text, nil without a selection. Wrapped rows join
  # without a line break; trailing blanks of each row are dropped.
  def selected_text : String?
    return nil unless range = selection_range
    list, i0, c0, i1, c1 = range
    if @sel_kind.block?
      lo, hi = {c0, c1}.min, {c0, c1}.max
      String.build do |io|
        (i0..i1).each do |i|
          io << '\n' if i > i0
          io << row_slice(list.at(i), lo, hi)
        end
      end
    else
      text_between(list, list.at(i0), c0, list.at(i1), c1)
    end
  end

  # :nodoc:
  # The selected columns of *ref* (a row of the view), nil when none.
  def selection_span(ref : Ref) : {Int32, Int32}?
    return nil unless range = selection_range
    list, i0, c0, i1, c1 = range
    i = list.index(ref)
    return nil unless i0 <= i <= i1
    return { {c0, c1}.min, {c0, c1}.max } if @sel_kind.block?
    from = i == i0 ? c0 : 0
    to = i == i1 ? c1 : list.cols - 1
    {from, to}
  end

  # The list and the first and last row index and column of the
  # selection, grown to its kind.
  private def selection_range : {PageList, Int32, Int32, Int32, Int32}?
    return nil unless (a = @sel_anchor) && (h = @sel_head) && (list = @sel_list)
    return nil unless list.same?(shown_screen.list)
    ai = list.index(a.ref)
    hi = list.index(h.ref)
    ac = a.col
    hc = h.col
    return {list, Math.min(ai, hi), Math.min(ac, hc), Math.max(ai, hi), Math.max(ac, hc)} if @sel_kind.block?
    if {hi, hc} < {ai, ac}
      ai, hi = hi, ai
      ac, hc = hc, ac
    end
    case @sel_kind
    when .words?
      ac = word_edge(list.at(ai), ac, -1)
      hc = word_edge(list.at(hi), hc, 1)
    when .lines?
      ref = list.at(ai)
      while ref.flags.continued? && (prev = list.offset(ref, -1))
        ref = prev
      end
      ai = list.index(ref)
      ref = list.at(hi)
      while ref.flags.wrapped? && (nxt = list.offset(ref, 1))
        ref = nxt
      end
      hi = list.index(ref)
      ac = 0
      hc = list.cols - 1
    end
    {list, ai, ac, hi, hc}
  end

  # The first (*dir* -1) or last (*dir* 1) column of the word at *col*.
  private def word_edge(ref : Ref, col : Int32, dir : Int32) : Int32
    return col unless word_char?(ref, col)
    while 0 <= col + dir < ref.page.cols && word_char?(ref, col + dir)
      col += dir
    end
    col
  end

  private def word_char?(ref : Ref, col : Int32) : Bool
    cell = ref[col]
    return word_char?(ref, col - 1) if cell.width.tail? && col > 0
    return false if cell.blank?
    return true if cell.cluster?
    ch = cell.rune.unsafe_chr
    ch.alphanumeric? || @options.word_chars.includes?(ch)
  end

  # :nodoc:
  # The row at row *y* of the view.
  def view_ref(y : Int32) : Ref
    list = shown_screen.list
    if pin = @view
      list.offset(pin.ref, y) || list[list.rows - 1]
    else
      list[y.clamp(0, list.rows - 1)]
    end
  end

  # The text from column *c0* of *from* to column *c1* of *to*.
  private def text_between(list : PageList, from : Ref, c0 : Int32, to : Ref, c1 : Int32) : String
    String.build do |io|
      ref = from
      loop do
        last = ref.same?(to)
        first = ref.same?(from)
        io << row_slice(ref, first ? c0 : 0, last ? c1 : list.cols - 1, trim: !ref.flags.wrapped? || last)
        break if last
        io << '\n' unless ref.flags.wrapped?
        ref = list.offset(ref, 1) || break
      end
    end
  end

  # The text of columns *c0* to *c1* of *ref*, trailing blanks dropped
  # with *trim*.
  private def row_slice(ref : Ref, c0 : Int32, c1 : Int32, trim : Bool = true) : String
    text = String.build do |io|
      (c0..Math.min(c1, ref.page.cols - 1)).each do |x|
        cell = ref[x]
        next if cell.width.tail? || cell.width.head?
        if m = ref.page.multi(ref.row, x)
          next unless m.dx == 0 && m.dy == 0
        end
        if t = ref.page.cluster(ref.row, x)
          io << t
        else
          io << (cell.blank? ? ' ' : cell.rune.unsafe_chr)
        end
      end
    end
    trim ? text.rstrip(' ') : text
  end
end
