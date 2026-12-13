require "html"

class TermUtil::Terminal
  # The formats `#capture` writes.
  enum CaptureFormat
    # Plain text: one line per logical line, wrapped rows joined and
    # trailing blanks dropped.
    Text
    # A `<pre>` element with the colors and attributes as inline styles
    # and hyperlinks as `<a>` elements, one line per row.
    Html
    # An escape sequence stream that recreates the rows, their styles,
    # hyperlinks, shell integration marks and line sizes, the cursor, its
    # pen and its visibility and shape when fed to a fresh `Terminal` of
    # the same size whose history holds the captured rows.
    Vt
  end

  # Returns the text from column *from*[0] of row *from*[1] to column
  # *to*[0] of row *to*[1], both included, of the screen in use: rows
  # count from the top of the screen, negative ones go into history.
  # Wrapped rows join without a line break and trailing blanks drop.
  #
  # ```
  # terminal.text_range({0, -terminal.history_size}, {terminal.cols - 1, terminal.rows - 1})
  # ```
  def text_range(from : {Int32, Int32}, to : {Int32, Int32}) : String
    list = main.list
    i0 = capture_index(list, from[1])
    i1 = capture_index(list, to[1])
    c0 = from[0].clamp(0, list.cols - 1)
    c1 = to[0].clamp(0, list.cols - 1)
    i0, c0, i1, c1 = i1, c1, i0, c0 if {i0, c0} > {i1, c1}
    text_between(list, list.at(i0), c0, list.at(i1), c1)
  end

  # Returns the screen in use as *format*, with the history above it
  # unless *history* is false. With *images*, a `CaptureFormat::Vt`
  # capture also recreates the images, their placements and animations.
  #
  # ```
  # copy = TermUtil::Terminal.new(terminal.cols, terminal.rows)
  # copy.feed(terminal.capture(:vt))
  # ```
  def capture(format : CaptureFormat = :text, history : Bool = true, state : Bool = false,
              images : Bool = false) : String
    String.build { |io| capture(io, format, history, state, images) }
  end

  # Writes the screen in use to *io* as *format*, with the history above
  # it unless *history* is false.
  #
  # With *state*, a `CaptureFormat::Vt` stream recreates the whole
  # terminal a client needs to mirror it: the main screen and, when in
  # use, the alternate screen above it, then the scroll margins, the
  # modes that differ from their power-on values, the keyboard protocol
  # flags and the titles the program set. Other formats ignore *state*
  # and *images*.
  def capture(io : IO, format : CaptureFormat = :text, history : Bool = true, state : Bool = false,
              images : Bool = false) : Nil
    list = main.list
    first = history ? list.first_shown : list.active_top
    case format
    in .text? then capture_text(io, list, first)
    in .html? then capture_html(io, list, first)
    in .vt?
      write_images(io) if images
      if state
        capture_state(io, history, images)
      else
        VtCapture.new(io, self, list, images).write(first, main.cursor)
      end
    end
  end

  # The modes `#capture` with state leaves alone: the alternate screen
  # and origin mode have their own sequences, DECCOLM clears the screen,
  # the cursor's visibility comes with its place and fixed modes cannot
  # change.
  private STATE_SKIPPED = {Mode::AltScreen, Mode::Origin, Mode::Columns132, Mode::CursorVisible}

  private def capture_state(io : IO, history : Bool, images : Bool) : Nil
    io << "\e]2;" << @title.delete(&.control?) << "\e\\" unless @title.empty?
    io << "\e]1;" << @icon_title.delete(&.control?) << "\e\\" unless @icon_title.empty?
    primary = @pages[@page]
    plist = primary.list
    VtCapture.new(io, self, plist, images).write(history ? plist.first_shown : plist.active_top, primary.cursor)
    flags = @kitty_main.last
    io << "\e[>" << flags.value << 'u' unless flags.none?
    screen = primary
    if @modes[Mode::AltScreen]
      screen = @alt
      io << "\e[?1049h\e[H"
      VtCapture.new(io, self, @alt.list, images).write(@alt.list.active_top, @alt.cursor)
      flags = @kitty_alt.last
      io << "\e[>" << flags.value << 'u' unless flags.none?
    end
    io << "\e[>4;" << @modify_other_keys << 'm' unless @modify_other_keys == 0
    MODES.each do |(mode, dec, number, on)|
      next if @modes[mode] == on || STATE_SKIPPED.includes?(mode) || FIXED_MODES.includes?(mode)
      io << (dec ? "\e[?" : "\e[") << number << (@modes[mode] ? 'h' : 'l')
    end
    left, right = screen.lr_margins
    vertical = !(screen.top == 0 && screen.bottom == rows - 1)
    horizontal = @modes[Mode::LeftRightMargins] && !(left == 0 && right == cols - 1)
    if vertical || horizontal
      io << "\e7"
      io << "\e[" << screen.top + 1 << ';' << screen.bottom + 1 << 'r' if vertical
      io << "\e[" << left + 1 << ';' << right + 1 << 's' if horizontal
      io << "\e8"
    end
    return unless @modes[Mode::Origin]
    cursor = screen.cursor
    io << "\e[?6h\e[" << cursor.y - screen.top + 1 << ';' << cursor.x - screen.left + 1 << 'H'
  end

  # The index in *list* of row *y* counted from the screen's top.
  private def capture_index(list : PageList, y : Int32) : Int32
    (list.active_top + y).clamp(list.first_shown, list.active_top + list.rows - 1)
  end

  private def capture_text(io : IO, list : PageList, first : Int32) : Nil
    last = list.active_top + list.rows - 1
    text = text_between(list, list.at(first), 0, list.at(last), list.cols - 1)
    io << text.rstrip('\n')
  end

  private def capture_html(io : IO, list : PageList, first : Int32) : Nil
    fg = Palette.to_hex(@colors[Palette::FOREGROUND])
    bg = Palette.to_hex(@colors[Palette::BACKGROUND])
    io << %(<pre style="color:) << fg << ";background-color:" << bg << %(">)
    (first...list.active_top + list.rows).each do |i|
      io << '\n' unless i == first
      html_row(io, list.at(i))
    end
    io << "</pre>"
  end

  # Writes the cells of *ref* as runs of one style and hyperlink.
  private def html_row(io : IO, ref : Ref) : Nil
    page = ref.page
    width = row_width(ref)
    style = Style::DEFAULT
    link = nil
    open = false
    width.times do |x|
      cell = ref[x]
      next if cell.width.tail?
      if m = page.multi(ref.row, x)
        next unless m.origin?
      end
      s = page.styles[cell.style]
      l = cell.link == 0 ? nil : page.links[cell.link]
      if !open || s != style || l != link
        io << "</span>" if open
        io << "</a>" if link && link != l
        io << %(<a href=") << HTML.escape(l.uri) << %(">) if l && l != link
        io << %(<span style=") << html_style(s) << %(">)
        style, link, open = s, l, true
      end
      if text = page.cluster(ref.row, x)
        HTML.escape(text, io)
      elsif cell.blank?
        io << ' '
      else
        HTML.escape(cell.rune.unsafe_chr.to_s, io)
      end
    end
    io << "</span>" if open
    io << "</a>" if link
  end

  # The inline CSS of *style* with the terminal's colors.
  private def html_style(style : Style) : String
    a = style.attr
    fg = capture_rgb(style.fg)
    bg = capture_rgb(style.bg)
    fg, bg = bg, fg if a.reverse?
    String.build do |io|
      io << "color:" << Palette.to_hex(fg) << ';'
      io << "background-color:" << Palette.to_hex(bg) << ';' if a.reverse? || style.bg != Palette::BACKGROUND
      io << "font-weight:bold;" if a.bold?
      io << "opacity:0.5;" if a.faint?
      io << "font-style:italic;" if a.italic?
      io << "visibility:hidden;" if a.invisible?
      lines = [] of String
      lines << "underline" unless a.underline_style.none?
      lines << "line-through" if a.struck?
      lines << "overline" if style.overline
      lines << "blink" if a.blink?
      unless lines.empty?
        io << "text-decoration-line:" << lines.join(' ') << ';'
        io << "text-decoration-style:" << UNDERLINE_CSS[a.underline_style.value] << ';' unless a.underline_style.none?
        io << "text-decoration-color:" << Palette.to_hex(capture_rgb(style.ul)) << ';' unless style.ul == Palette::UNSET
      end
    end
  end

  # The CSS `text-decoration-style` of each `UnderlineStyle`.
  private UNDERLINE_CSS = {"solid", "solid", "double", "wavy", "dotted", "dashed"}

  # The RGB of color *c*, a palette index or a true color.
  private def capture_rgb(c : UInt32) : Palette::RGB
    TrueColor.true?(c) ? Palette.unpack(c) : @colors[c]
  end

  # The columns of *ref*: half for double width or height rows.
  protected def row_width(ref : Ref) : Int32
    cols = ref.page.cols
    (ref.flags & RowFlags::SIZE).none? ? cols : Math.max(cols // 2, 1)
  end

  # Writes rows as the escape sequences that recreate them.
  private class VtCapture
    @style = Style::DEFAULT
    @link : Link? = nil
    @guarded = false
    # The column the cursor is at, and whether the next print wraps.
    @x = 0
    @pending = false
    # Whether the cursor entered the row being written by wrapping.
    @carry = false
    # The list index of the row being written.
    @index = 0

    def initialize(@io : IO, @terminal : Terminal, @list : PageList, @images : Bool = false)
    end

    def write(first : Int32, cursor : Cursor) : Nil
      last = @list.active_top + @list.rows - 1
      (first..last).each do |i|
        ref = @list.at(i)
        @index = i
        row(ref, i == last ? nil : @list.at(i + 1))
      end
      place_cursor(cursor)
    end

    # Writes *ref*, ending so that *after*, the row below, continues it
    # when *ref* wrapped.
    private def row(ref : Ref, after : Ref?) : Nil
      page = ref.page
      width = @terminal.row_width(ref)
      start_row
      size = ref.flags & RowFlags::SIZE
      sized = !size.none?
      if sized && !@carry
        @io << LINE_SIZES[size]
        sized = false
      end
      width.times do |x|
        cell = ref[x]
        next if cell.width.tail?
        if m = page.multi(ref.row, x)
          sized_cell(ref, x, m) if m.origin? && m.dy == 0
        elsif cell.width.head?
          blank_cell(ref, x) unless x == width - 1 && wide_wrap?(ref, after)
        elsif cell.blank?
          blank_cell(ref, x) unless cell.style == 0
        else
          print_cell(ref, x)
        end
        if sized
          @io << LINE_SIZES[size]
          sized = false
        end
      end
      @carry = false
      output_end(ref)
      marks(ref)
      @terminal.write_placements(@io, @list, @index) if @images
      if after.nil?
      elsif ref.flags.wrapped?
        wrap(ref, width, after)
      else
        pen(Style::DEFAULT, @link, @guarded) unless @style.bg == Palette::BACKGROUND
        @io << "\r\n"
        @x = 0
        @pending = false
      end
    end

    # Whether *ref* wrapped because the first cell of *after* was too wide
    # for its last column.
    private def wide_wrap?(ref : Ref, after : Ref?) : Bool
      !!after && ref.flags.wrapped? && after[0].width.wide? && !after.page.multi(after.row, 0)
    end

    # Moves into the row below a wrapped one with a print, so it wraps,
    # and erases what that print left.
    private def start_row : Nil
      return unless @pending
      pen(Style::DEFAULT, nil, false)
      @io << " \b\e[X"
      @x = 0
      @pending = false
      @carry = true
    end

    # Leaves the cursor so the next print wraps into the row below.
    private def wrap(ref : Ref, width : Int32, after : Ref) : Nil
      return if @pending
      x = width - 1
      move(x)
      if wide_wrap?(ref, after)
        # The wide first cell of *after* prints here and wraps by itself.
        pen(Style::DEFAULT, @link, @guarded) unless @style.bg == Palette::BACKGROUND
        @x = 0
        @carry = true
        return
      end
      pen(ref.page.styles[ref[x].style], nil, false)
      @io << " \e7\e[X\e8"
      @pending = true
    end

    # Writes OSC 133 D where the last command's output ended, when that is
    # on *ref*.
    private def output_end(ref : Ref) : Nil
      pin = @terminal.output_end(@list) || return
      return unless pin.ref.same?(ref)
      move(pin.col)
      @io << "\e]133;D\e\\"
    end

    # Writes the OSC 133 marks of *ref*.
    private def marks(ref : Ref) : Nil
      flags = ref.flags
      if flags.prompt?
        clicks = @terminal.click_events
        @io << (clicks == 0 ? "\e]133;A\e\\" : "\e]133;A;click_events=#{clicks}\e\\")
      end
      @io << "\e]133;A;k=s\e\\" if flags.secondary_prompt?
      @io << "\e]133;D;1\e\\" if flags.failed?
      @io << "\e]133;C\e\\" if flags.output?
      @io << "\e]1337;SetMark\e\\" if flags.mark?
    end

    private def print_cell(ref : Ref, x : Int32) : Nil
      cell = ref[x]
      page = ref.page
      move(x)
      pen(page.styles[cell.style], cell.link == 0 ? nil : page.links[cell.link], cell.protected?)
      if text = page.cluster(ref.row, x)
        @io << text
      else
        @io << cell.rune.unsafe_chr
      end
      advance(cell.width.wide? ? 2 : 1, ref)
    end

    private def sized_cell(ref : Ref, x : Int32, m : MultiCell) : Nil
      cell = ref[x]
      page = ref.page
      move(x)
      pen(page.styles[cell.style], cell.link == 0 ? nil : page.links[cell.link], cell.protected?)
      @io << "\e]66;s=" << m.scale << ":w=" << m.width
      @io << ":n=" << m.num << ":d=" << m.den unless m.den == 0
      @io << ":v=" << m.valign unless m.valign == 0
      @io << ":h=" << m.halign unless m.halign == 0
      @io << ';' << (page.cluster(ref.row, x) || cell.rune.unsafe_chr) << "\e\\"
      advance(m.cols.to_i, ref)
    end

    # Erases the cell at *x* in its style's background.
    private def blank_cell(ref : Ref, x : Int32) : Nil
      move(x)
      pen(ref.page.styles[ref[x].style], @link, @guarded)
      @io << "\e[X"
    end

    private def advance(n : Int32, ref : Ref) : Nil
      @x += n
      width = @terminal.row_width(ref)
      if @x >= width
        @x = width - 1
        @pending = true
      end
    end

    private def move(x : Int32) : Nil
      return if @x == x && !@pending
      @io << "\e[" << x + 1 << 'G'
      @x = x
      @pending = false
    end

    # Sets the pen to *style*, *link* and *guarded* where they differ.
    private def pen(style : Style, link : Link?, guarded : Bool) : Nil
      unless style == @style
        @io << "\e["
        @terminal.sgr_params(@io, style)
        @io << 'm'
        @style = style
      end
      unless same_link?(link, @link)
        @io << "\e]8;"
        if link
          @io << "id=" << link.id unless link.id.empty?
          @io << ';' << link.uri
        else
          @io << ';'
        end
        @io << "\e\\"
        @link = link
      end
      unless guarded == @guarded
        @io << (guarded ? "\e[1\"q" : "\e[0\"q")
        @guarded = guarded
      end
    end

    private def same_link?(a : Link?, b : Link?) : Bool
      return a.nil? && b.nil? unless a && b
      a.id == b.id && a.uri == b.uri
    end

    # Puts the cursor at *cursor*'s place, wrap state and pen, then sets
    # its visibility and shape.
    private def place_cursor(cursor : Cursor) : Nil
      ref = @list[cursor.y]
      @io << "\e[" << cursor.y + 1 << ';' << cursor.x + 1 << 'H'
      @x = cursor.x
      @pending = false
      if cursor.pending?
        x = cursor.x
        x -= 1 if x > 0 && ref[x].width.tail?
        cell = ref[x]
        if (m = ref.page.multi(ref.row, x)) && m.origin?
          @x = -1
          sized_cell(ref, x, m)
        elsif cell.blank? || cell.width.head? || ref.page.multi(ref.row, x)
          @x = -1
          move(x)
          pen(ref.page.styles[cell.style], nil, false)
          @io << " \e7\e[X\e8"
        else
          @x = -1
          print_cell(ref, x)
        end
      end
      pen(cursor.pen, cursor.link, cursor.guarded?)
      @io << "\e[?25l" unless @terminal.mode?(Mode::CursorVisible)
      @io << "\e[" << @terminal.cursor_style << " q" unless @terminal.cursor_style == 0
    end

    # The sequences of `RowFlags::SIZE`: DECDHL top and bottom, DECDWL.
    private LINE_SIZES = {
      RowFlags::DoubleTop    => "\e#3",
      RowFlags::DoubleBottom => "\e#4",
      RowFlags::DoubleWidth  => "\e#6",
    }
  end
end
