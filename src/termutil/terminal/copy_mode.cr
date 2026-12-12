class TermUtil::Terminal
  # Where `#copy_move` moves copy mode's cursor.
  enum CopyMotion
    # A column left, on its row.
    Left
    # A column right, on its row.
    Right
    # A row up.
    Up
    # A row down.
    Down
    # To the start of the next word (vi `w`).
    WordNext
    # To the start of this or the previous word (vi `b`).
    WordPrevious
    # To the end of this or the next word (vi `e`).
    WordEnd
    # To the row's first column (vi `0`).
    LineStart
    # To the row's first character that is not blank (vi `^`).
    LineText
    # To the row's last character that is not blank (vi `$`).
    LineEnd
    # To the view's top row (vi `H`).
    ViewTop
    # To the view's middle row (vi `M`).
    ViewMiddle
    # To the view's bottom row (vi `L`).
    ViewBottom
    # Half a view up, scrolling with it.
    HalfPageUp
    # Half a view down, scrolling with it.
    HalfPageDown
    # A view up, scrolling with it.
    PageUp
    # A view down, scrolling with it.
    PageDown
    # To the first row of the history (vi `gg`).
    Top
    # To the last row with text (vi `G`).
    Bottom
    # To the prompt (OSC 133 A) above.
    PreviousPrompt
    # To the prompt below.
    NextPrompt
  end

  @copy : Pin? = nil
  @copy_list : PageList? = nil

  # Starts copy mode: a cursor over the history and the screen that
  # `#copy_move` moves and `#copy_select` selects from. It starts at the
  # terminal's cursor while the view is at the bottom, else at the start
  # of the view's last row.
  def copy_start : Nil
    copy_stop
    list = shown_screen.list
    if @view
      i = view_top + list.rows - 1
      col = 0
    else
      c = shown_screen.cursor
      i = list.active_top + c.y.clamp(0, list.rows - 1)
      col = c.x.clamp(0, list.cols - 1)
    end
    ref = list.at(i)
    @copy_list = list
    @copy = list.track(Pin.new(ref.page, ref.row, head_col(ref, col)))
  end

  # Ends copy mode; the selection stays.
  def copy_stop : Nil
    if (pin = @copy) && (list = @copy_list)
      list.untrack(pin)
    end
    @copy = nil
    @copy_list = nil
  end

  # Returns whether copy mode is on. It goes off by itself when the shown
  # screen changes (the alternate screen comes or goes).
  def copy_mode? : Bool
    !@copy.nil? && !!@copy_list.try(&.same?(shown_screen.list))
  end

  # Returns copy mode's cursor as the column and the row of the view (a
  # row outside `0...rows` when it is out of view), nil outside copy mode.
  def copy_cursor : {Int32, Int32}?
    return nil unless copy_mode? && (pin = @copy) && (list = @copy_list)
    {pin.col, list.index(pin.ref) - view_top}
  end

  # Moves copy mode's cursor by *motion*, *count* times, scrolls the view
  # to show it and moves the selection's end with it. Does nothing outside
  # copy mode.
  def copy_move(motion : CopyMotion, count : Int32 = 1) : Nil
    return unless copy_mode? && (pin = @copy) && (list = @copy_list)
    count = Math.max(count, 1)
    i = list.index(pin.ref)
    c = pin.col
    first = list.first_shown
    last = list.total - 1
    top = view_top
    rows = list.rows
    case motion
    in .left?            then c = Math.max(c - count, 0)
    in .right?           then c = Math.min(c + count, list.cols - 1)
    in .up?              then i -= count
    in .down?            then i += count
    in .word_next?       then count.times { i, c = word_next(list, i, c) }
    in .word_previous?   then count.times { i, c = word_previous(list, i, c) }
    in .word_end?        then count.times { i, c = word_end(list, i, c) }
    in .line_start?      then c = 0
    in .line_text?       then c = text_start(list.at(i))
    in .line_end?        then c = text_end(list.at(i))
    in .view_top?        then i = top
    in .view_middle?     then i = top + (Math.min(rows, last - top + 1) - 1) // 2
    in .view_bottom?     then i = top + rows - 1
    in .top?             then i = first
    in .bottom?          then i = last_text_row(list)
    in .previous_prompt? then i = prompt_row(list, i, -count) || i
    in .next_prompt?     then i = prompt_row(list, i, count) || i
    in .half_page_up?, .half_page_down?, .page_up?, .page_down?
      n = (motion.half_page_up? || motion.half_page_down? ? Math.max(rows // 2, 1) : Math.max(rows - 1, 1)) * count
      n = -n if motion.half_page_down? || motion.page_down?
      scroll_view(n)
      i -= n
    end
    i = i.clamp(first, last)
    if motion.view_top? || motion.view_middle? || motion.view_bottom? || motion.top? || motion.bottom? ||
       motion.previous_prompt? || motion.next_prompt?
      c = text_start(list.at(i))
    end
    copy_place(list, pin, i, c)
  end

  # Moves copy mode's cursor to column *col* of the view's row *row* (a
  # row outside `0...rows` scrolls the view toward it) and moves the
  # selection's end with it, as a pointer does. Does nothing outside copy
  # mode.
  def copy_point(col : Int32, row : Int32) : Nil
    return unless copy_mode? && (pin = @copy) && (list = @copy_list)
    copy_place(list, pin, (view_top + row).clamp(list.first_shown, list.total - 1), col)
  end

  # Starts a selection of *kind* at copy mode's cursor; with a selection
  # of that kind already, drops it; with one of another kind, makes it
  # that kind. Does nothing outside copy mode.
  def copy_select(kind : SelectionKind = SelectionKind::Chars) : Nil
    return unless copy_mode? && (pin = @copy) && (list = @copy_list)
    if selection? && @sel_list.try(&.same?(list))
      if @sel_kind == kind
        clear_selection
      else
        @sel_kind = kind
        damage
      end
      return
    end
    clear_selection
    @sel_list = list
    @sel_kind = kind
    @sel_anchor = list.track(Pin.new(pin.page, pin.row, pin.col))
    @sel_head = list.track(Pin.new(pin.page, pin.row, pin.col))
    damage
  end

  # Moves copy mode's cursor to the next match of the search (`#search`)
  # above (*backward*) or below it, makes that match current and shows
  # it; returns whether there was one.
  def copy_find(backward : Bool = true) : Bool
    return false unless copy_mode? && (pin = @copy) && (list = @copy_list) && @search_pattern
    i = list.index(pin.ref)
    return false unless find(list, i, backward ? pin.col : pin.col + 1, backward)
    return false unless m = @match
    damage
    copy_place(list, pin, list.index(m[1].ref), m[1].col)
    true
  end

  # Puts copy mode's cursor at row index *i*, column *c*, shows it and
  # moves the selection's end there.
  private def copy_place(list : PageList, pin : Pin, i : Int32, c : Int32) : Nil
    ref = list.at(i)
    pin.page = ref.page
    pin.row = ref.row
    pin.col = head_col(ref, c.clamp(0, list.cols - 1))
    top = view_top
    if i < top
      scroll_view(top - i)
    elsif i >= top + list.rows
      scroll_view(top + list.rows - 1 - i)
    end
    if (head = @sel_head) && @sel_list.try(&.same?(list))
      head.page = pin.page
      head.row = pin.row
      head.col = pin.col
      damage
    end
    @full_damage = true
  end

  # The column of the wide character *col* is part of.
  private def head_col(ref : Ref, col : Int32) : Int32
    col > 0 && ref[col].width.tail? ? col - 1 : col
  end

  # Whether column *col* of *ref* shows nothing: empty or a space.
  private def space?(ref : Ref, col : Int32) : Bool
    cell = ref[col]
    cell.blank? || (!cell.width.tail? && !cell.cluster? && cell.rune == 0x20)
  end

  # The first column of *ref* that is not blank, 0 when all are.
  private def text_start(ref : Ref) : Int32
    ref.page.cols.times { |x| return head_col(ref, x) unless space?(ref, x) }
    0
  end

  # The last column of *ref* that is not blank, 0 when all are.
  private def text_end(ref : Ref) : Int32
    (ref.page.cols - 1).downto(0) { |x| return head_col(ref, x) unless space?(ref, x) }
    0
  end

  # The last row index of the shown screen with text, its top row when
  # none has.
  private def last_text_row(list : PageList) : Int32
    (list.total - 1).downto(list.active_top) do |i|
      ref = list.at(i)
      return i if ref.page.cols.times.any? { |x| !space?(ref, x) }
    end
    list.active_top
  end

  # The row index of the *delta*-th prompt above (negative) or below row
  # index *i*, nil when there are not that many.
  private def prompt_row(list : PageList, i : Int32, delta : Int32) : Int32?
    ref = list.at(i)
    step = delta < 0 ? -1 : 1
    left = delta.abs
    while (ref = list.offset(ref, step)) && list.index(ref) >= list.first_shown
      next unless ref.flags.prompt?
      left -= 1
      return list.index(ref) if left == 0
    end
    nil
  end

  # Word motions walk the positions of the rows in order, with a blank
  # between rows that did not wrap (column `cols`), and group them by
  # class: 0 blank, 1 word characters, 2 other characters.

  private def word_class(list : PageList, i : Int32, c : Int32) : Int32
    return 0 if c >= list.cols
    ref = list.at(i)
    c = head_col(ref, c)
    return 0 if space?(ref, c)
    word_char?(ref, c) ? 1 : 2
  end

  private def step_forward(list : PageList, i : Int32, c : Int32) : {Int32, Int32}?
    last = list.total - 1
    return i < last ? {i + 1, 0} : nil if c >= list.cols
    return {i, c + 1} if c + 1 < list.cols
    return {i, list.cols} unless list.at(i).flags.wrapped?
    i < last ? {i + 1, 0} : nil
  end

  private def step_back(list : PageList, i : Int32, c : Int32) : {Int32, Int32}?
    return {i, list.cols - 1} if c >= list.cols
    return {i, c - 1} if c > 0
    return nil if i - 1 < list.first_shown
    list.at(i - 1).flags.wrapped? ? {i - 1, list.cols - 1} : {i - 1, list.cols}
  end

  # A position on a row's end blank lands on its last column.
  private def land(list : PageList, at : {Int32, Int32}) : {Int32, Int32}
    i, c = at
    {i, Math.min(c, list.cols - 1)}
  end

  private def word_next(list : PageList, i : Int32, c : Int32) : {Int32, Int32}
    at = {i, c}
    kind = word_class(list, i, c)
    if kind != 0
      while (nxt = step_forward(list, *at)) && word_class(list, *nxt) == kind
        at = nxt
      end
      at = step_forward(list, *at) || return land(list, at)
    end
    while word_class(list, *at) == 0
      at = step_forward(list, *at) || return land(list, at)
    end
    land(list, at)
  end

  private def word_previous(list : PageList, i : Int32, c : Int32) : {Int32, Int32}
    at = step_back(list, i, c) || return {i, c}
    while word_class(list, *at) == 0
      at = step_back(list, *at) || return land(list, at)
    end
    kind = word_class(list, *at)
    while (prev = step_back(list, *at)) && word_class(list, *prev) == kind
      at = prev
    end
    land(list, at)
  end

  private def word_end(list : PageList, i : Int32, c : Int32) : {Int32, Int32}
    at = step_forward(list, i, c) || return {i, c}
    while word_class(list, *at) == 0
      at = step_forward(list, *at) || return land(list, at)
    end
    kind = word_class(list, *at)
    while (nxt = step_forward(list, *at)) && word_class(list, *nxt) == kind
      at = nxt
    end
    land(list, at)
  end
end
