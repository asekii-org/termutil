require "set"

module TermUtil
  # Returns a mouse pointer shape, named after the CSS `cursor` values (the
  # names of the pointer shape protocol, OSC 22).
  #
  # ```
  # TermUtil::PointerShape::NsResize.css                                           # => "ns-resize"
  # TermUtil::PointerShape::Grabbing.resolve(Set{TermUtil::PointerShape::Pointer}) # => Pointer
  # ```
  enum PointerShape
    Alias
    AllScroll
    Cell
    ColResize
    ContextMenu
    Copy
    Crosshair
    Default
    EResize
    EwResize
    Grab
    Grabbing
    Help
    Move
    NResize
    NeResize
    NeswResize
    NoDrop
    NotAllowed
    NsResize
    NwResize
    NwseResize
    Pointer
    Progress
    RowResize
    SResize
    SeResize
    SwResize
    Text
    VerticalText
    WResize
    Wait
    ZoomIn
    ZoomOut

    # Returns the shape with CSS name *name*, nil when there is none.
    def self.parse_css?(name : String) : PointerShape?
      POINTER_NAMES.index(name).try { |i| from_value(i) }
    end

    # Returns the CSS name.
    def css : String
      POINTER_NAMES[value]
    end

    # Returns this shape when *supported* holds it, else the closest
    # supported one (`Copy` → `Default`, `Grabbing` → `Grab` → `Pointer`
    # → `Default` and the like); nil when none is.
    def resolve(supported : Set(PointerShape)) : PointerShape?
      shape = self
      while shape
        return shape if supported.includes?(shape)
        shape = POINTER_FALLBACK[shape]?
      end
    end
  end

  # The CSS names, in member order.
  private POINTER_NAMES = {
    "alias", "all-scroll", "cell", "col-resize", "context-menu", "copy", "crosshair", "default",
    "e-resize", "ew-resize", "grab", "grabbing", "help", "move", "n-resize", "ne-resize",
    "nesw-resize", "no-drop", "not-allowed", "ns-resize", "nw-resize", "nwse-resize", "pointer",
    "progress", "row-resize", "s-resize", "se-resize", "sw-resize", "text",
    "vertical-text", "w-resize", "wait", "zoom-in", "zoom-out",
  }

  # The shape to try when a terminal lacks one; chains end at `Default`.
  private POINTER_FALLBACK = {
    PointerShape::Alias        => PointerShape::Copy,
    PointerShape::AllScroll    => PointerShape::Move,
    PointerShape::Cell         => PointerShape::Crosshair,
    PointerShape::ColResize    => PointerShape::EwResize,
    PointerShape::ContextMenu  => PointerShape::Default,
    PointerShape::Copy         => PointerShape::Default,
    PointerShape::Crosshair    => PointerShape::Default,
    PointerShape::EResize      => PointerShape::EwResize,
    PointerShape::EwResize     => PointerShape::Default,
    PointerShape::Grab         => PointerShape::Pointer,
    PointerShape::Grabbing     => PointerShape::Grab,
    PointerShape::Help         => PointerShape::Default,
    PointerShape::Move         => PointerShape::Grabbing,
    PointerShape::NResize      => PointerShape::NsResize,
    PointerShape::NeResize     => PointerShape::NeswResize,
    PointerShape::NeswResize   => PointerShape::Default,
    PointerShape::NoDrop       => PointerShape::NotAllowed,
    PointerShape::NotAllowed   => PointerShape::Default,
    PointerShape::NsResize     => PointerShape::Default,
    PointerShape::NwResize     => PointerShape::NwseResize,
    PointerShape::NwseResize   => PointerShape::Default,
    PointerShape::Pointer      => PointerShape::Default,
    PointerShape::Progress     => PointerShape::Wait,
    PointerShape::RowResize    => PointerShape::NsResize,
    PointerShape::SResize      => PointerShape::NsResize,
    PointerShape::SeResize     => PointerShape::NwseResize,
    PointerShape::SwResize     => PointerShape::NeswResize,
    PointerShape::Text         => PointerShape::Default,
    PointerShape::VerticalText => PointerShape::Text,
    PointerShape::WResize      => PointerShape::EwResize,
    PointerShape::Wait         => PointerShape::Default,
    PointerShape::ZoomIn       => PointerShape::Default,
    PointerShape::ZoomOut      => PointerShape::Default,
  }
end
