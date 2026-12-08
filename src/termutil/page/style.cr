module TermUtil
  class Terminal
    # :nodoc:
    # The rendition of a cell: colors in `TermUtil::Color` values (palette
    # index, `TrueColor`, `Palette::FOREGROUND` or `Palette::BACKGROUND`),
    # *ul* the underline color (`Palette::UNSET`: the foreground) and the
    # SGR flags of *attr*.
    record Style, fg : UInt32 = Palette::FOREGROUND, bg : UInt32 = Palette::BACKGROUND,
      ul : UInt32 = Palette::UNSET, attr : Attr = Attr::None, overline : Bool = false do
      DEFAULT = Style.new

      def default? : Bool
        self == DEFAULT
      end

      # The style an erase leaves: only the background of this one.
      def blank : Style
        Style.new(bg: @bg)
      end
    end

    # :nodoc:
    # Values of one page numbered for its cells and counted by the cells
    # using them. Id 0 is the default value and is not counted.
    class RefSet(T)
      @list : Array(T)
      @refs = [0_u32]
      @ids : Hash(T, UInt16)
      @free = [] of UInt16
      # Counts the ids freed, so ids kept elsewhere can tell they may be stale.
      getter frees = 0_u64

      def initialize(default : T)
        @list = [default]
        @ids = {default => 0_u16}
      end

      # Returns the values in use besides the default.
      def size : Int32
        @ids.size - 1
      end

      @[AlwaysInline]
      def [](id : UInt16) : T
        @list.unsafe_fetch(id)
      end

      # Returns the id of *value*, counting one more use.
      def add(value : T) : UInt16
        id = @ids[value]? || new_id(value)
        retain(id)
        id
      end

      private def new_id(value : T) : UInt16
        if id = @free.pop?
          @list[id] = value
        else
          raise IndexError.new("more than 65535 values on a page") if @list.size > UInt16::MAX
          id = @list.size.to_u16
          @list << value
          @refs << 0_u32
        end
        @ids[value] = id
        id
      end

      # Returns the id of *value* without counting a use; a later `#retain`
      # (or `Page#write`) counts it.
      def intern(value : T) : UInt16
        id = add(value)
        @refs[id] -= 1 unless id == 0
        id
      end

      @[AlwaysInline]
      def retain(id : UInt16) : Nil
        @refs[id] += 1 unless id == 0
      end

      @[AlwaysInline]
      def release(id : UInt16) : Nil
        return if id == 0
        n = @refs[id] - 1
        @refs[id] = n
        return unless n == 0
        @ids.delete(@list[id])
        @free << id
        @frees &+= 1
      end
    end

    # :nodoc:
    alias StyleSet = RefSet(Style)

    # :nodoc:
    # No hyperlink: id 0 of a page's links.
    NO_LINK = Link.new("", "")

    # :nodoc:
    alias LinkSet = RefSet(Link)
  end
end
