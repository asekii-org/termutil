class TermUtil::Terminal
  # The shapes `CSI > Ps SP q` takes, as `#cursor_style` numbers; 4 follows
  # the main cursor.
  private EXTRA_SHAPES = {1 => 2, 2 => 6, 3 => 4, 29 => 0}

  # Extra cursors by `{x, y}` on the screen, kitty shape (1 block, 2 bar,
  # 3 underline, 29 follow the main cursor).
  @extra_cursors = {} of {Int32, Int32} => Int32
  @extra_text_spec = "0"
  @extra_cursor_spec = "0"

  # Returns the text color of extra cursors (`CSI > 30 SP q`): a palette
  # index or `TrueColor`, nil for the cell's background.
  getter extra_cursor_text_color : UInt32? = nil

  # Returns the color of extra cursors (`CSI > 40 SP q`), nil for the
  # cursor color.
  getter extra_cursor_color : UInt32? = nil

  # :nodoc:
  # Returns the extra cursors (kitty's multiple cursors protocol) on screen
  # row *ref*: each column with its `#cursor_style` number.
  def extra_cursors(ref : Ref) : Array({Int32, Int32})
    found = [] of {Int32, Int32}
    @extra_cursors.each do |(x, y), shape|
      next unless y < rows && @screen.ref(y).same?(ref)
      found << {x, shape == 29 ? cursor_style : EXTRA_SHAPES[shape]}
    end
    found
  end

  # `CSI > Ps ; … SP q`: sets, removes or reports extra cursors.
  private def multi_cursor(p : VT::Params) : Nil
    if p.empty?
      return csi_reply { |io| io << ">1;2;3;29;30;40;100;101 q" }
    end
    shape = p.raw(0) || 0
    case shape
    when 100 then return report_extra_cursors
    when 101
      return csi_reply { |io| io << ">101;30:" << @extra_text_spec << ";40:" << @extra_cursor_spec << " q" }
    when 30, 40 then return extra_cursor_colors(shape, p)
    end
    return unless shape == 0 || EXTRA_SHAPES.has_key?(shape)
    p.each_group do |i, n|
      next if i == 0
      args = Array(Int32).new(n) { |k| p.raw(i + k + 1) || 0 }
      case p.raw(i)
      when 0 then extra_at(shape, @screen.cursor.x, @screen.cursor.y)
      when 2 then args.each_slice(2) { |yx| extra_at(shape, yx[1] - 1, yx[0] - 1) if yx.size == 2 }
      when 4 then extra_rects(shape, args)
      end
    end
  end

  private def extra_at(shape : Int32, x : Int32, y : Int32) : Nil
    return unless 0 <= x < cols && 0 <= y < rows
    if shape == 0
      @extra_cursors.delete({x, y})
    else
      @extra_cursors[{x, y}] = shape
    end
    @screen.ref(y).page.dirty(@screen.ref(y).row)
  end

  # Rectangles `top:left:bottom:right` (1-based); fewer than four numbers
  # mean the whole screen.
  private def extra_rects(shape : Int32, args : Array(Int32)) : Nil
    if args.size < 4
      if shape == 0
        clear_extra_cursors
      else
        rows.times { |y| cols.times { |x| extra_at(shape, x, y) } }
      end
      return
    end
    args.each_slice(4) do |r|
      next unless r.size == 4
      top, left, bottom, right = r[0] - 1, r[1] - 1, r[2] - 1, r[3] - 1
      (Math.max(top, 0)..Math.min(bottom, rows - 1)).each do |y|
        (Math.max(left, 0)..Math.min(right, cols - 1)).each { |x| extra_at(shape, x, y) }
      end
    end
  end

  # `>100;shape:2:y:x;… SP q`.
  private def report_extra_cursors : Nil
    csi_reply do |io|
      io << ">100"
      @extra_cursors.each { |(x, y), shape| io << ';' << shape << ":2:" << y + 1 << ':' << x + 1 }
      io << " q"
    end
  end

  # `CSI > 30|40 ; spec SP q`: spec `0` unset, `1` special, `2:r:g:b` or
  # `5:index`.
  private def extra_cursor_colors(which : Int32, p : VT::Params) : Nil
    p.each_group do |i, n|
      next if i == 0
      args = Array(Int32).new(n) { |k| p.raw(i + k + 1) || 0 }
      kind = p.raw(i) || 0
      color, spec = case kind
                    when 2    then args.size >= 3 ? {TrueColor.pack(*{args[0], args[1], args[2]}.map(&.clamp(0, 255))), "2:#{args[0, 3].join(':')}"} : next
                    when 5    then args.size >= 1 && args[0] < 256 ? {args[0].to_u32, "5:#{args[0]}"} : next
                    when 0, 1 then {nil, kind.to_s}
                    else           next
                    end
      if which == 30
        @extra_cursor_text_color, @extra_text_spec = color, spec
      else
        @extra_cursor_color, @extra_cursor_spec = color, spec
      end
      @extra_cursors.each_key { |(_, y)| @screen.ref(y).page.dirty(@screen.ref(y).row) }
    end
  end

  private def clear_extra_cursors : Nil
    @extra_cursors.each_key { |(_, y)| @screen.ref(y).page.dirty(@screen.ref(y).row) if y < rows }
    @extra_cursors.clear
  end
end
