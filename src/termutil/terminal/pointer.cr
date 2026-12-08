class TermUtil::Terminal
  # Older X cursor names OSC 22 also takes.
  private POINTER_ALIASES = {
    "left_ptr" => PointerShape::Default, "xterm" => PointerShape::Text, "ibeam" => PointerShape::Text,
    "pointing_hand" => PointerShape::Pointer, "hand2" => PointerShape::Pointer, "hand" => PointerShape::Pointer,
    "question_arrow" => PointerShape::Help, "whats_this" => PointerShape::Help,
    "clock" => PointerShape::Wait, "watch" => PointerShape::Wait,
    "half-busy" => PointerShape::Progress, "left_ptr_watch" => PointerShape::Progress,
    "tcross" => PointerShape::Crosshair, "plus" => PointerShape::Cell, "cross" => PointerShape::Cell,
    "fleur" => PointerShape::Move, "pointer-move" => PointerShape::Move,
    "right_side" => PointerShape::EResize, "top_right_corner" => PointerShape::NeResize,
    "top_left_corner" => PointerShape::NwResize, "top_side" => PointerShape::NResize,
    "bottom_right_corner" => PointerShape::SeResize, "bottom_left_corner" => PointerShape::SwResize,
    "bottom_side" => PointerShape::SResize, "left_side" => PointerShape::WResize,
    "sb_h_double_arrow" => PointerShape::EwResize, "sb_v_double_arrow" => PointerShape::NsResize,
    "dnd-link" => PointerShape::Alias, "dnd-copy" => PointerShape::Copy, "dnd-none" => PointerShape::Grab,
    "crossed_circle" => PointerShape::NotAllowed, "forbidden" => PointerShape::NotAllowed,
    "zoom-in" => PointerShape::ZoomIn, "zoom-out" => PointerShape::ZoomOut,
  }

  # How many shapes each screen's OSC 22 stack holds.
  private POINTER_DEPTH = 16

  @pointer_main = [] of PointerShape
  @pointer_alt = [] of PointerShape

  # Returns the pointer shape the program asked for on the screen in view
  # (OSC 22), nil for the terminal's own choice.
  def pointer_shape : PointerShape?
    pointer_stack.last?
  end

  private def pointer_stack : Array(PointerShape)
    @modes[Mode::AltScreen] ? @pointer_alt : @pointer_main
  end

  private def pointer_named(name : String) : PointerShape?
    PointerShape.parse_css?(name) || POINTER_ALIASES[name]?
  end

  # OSC 22: `[=]names` replaces the top shape, `>names` pushes each, `<`
  # pops one, `?names` asks which are known (`1`/`0` each, or the shape of
  # `__current__`, `__default__`, `__grabbed__`).
  private def osc_pointer(arg : String, bell : Bool) : Nil
    op = arg[0]?
    op = '=' unless op && op.in?('=', '>', '<', '?')
    names = op == arg[0]? ? arg[1..] : arg
    stack = pointer_stack
    case op
    when '<'
      stack.pop?
    when '?'
      osc_reply(bell) do |io|
        io << "22;"
        names.split(',').join(io, ',') { |q, o| o << pointer_answer(q) }
      end
      return
    when '='
      shape = names.split(',').compact_map { |n| pointer_named(n) }.last?
      stack.pop?
      stack << shape if shape
    else
      names.split(',').each do |n|
        next unless shape = pointer_named(n)
        stack.shift if stack.size >= POINTER_DEPTH
        stack << shape
      end
    end
    @events << Event::PointerChanged.new(pointer_shape)
  end

  private def pointer_answer(q : String) : String
    case q
    when "__current__" then pointer_shape.try(&.css) || "0"
    when "__default__" then PointerShape::Text.css
    when "__grabbed__" then PointerShape::Default.css
    else                    pointer_named(q) ? "1" : "0"
    end
  end

  private def clear_pointer_shapes : Nil
    @pointer_main.clear
    @pointer_alt.clear
  end
end
