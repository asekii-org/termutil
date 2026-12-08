# :nodoc:
module TermUtil::VT
  # :nodoc:
  # The numeric parameters of a control sequence. A parameter may carry
  # sub-parameters separated by `:`, which `#each_group` keeps together.
  # Values saturate at 65535; an omitted parameter reads as 0. Parameters
  # past `MAX` are dropped.
  struct Params
    MAX = 32

    @values = StaticArray(UInt16, MAX).new(0_u16)
    # Bit *i*: parameter *i* is a sub-parameter of the one before.
    @subs = 0_u32
    # Bit *i*: parameter *i* has digits.
    @given = 0_u32
    @full = false
    getter size = 0

    def clear : Nil
      @size = 0
      @subs = 0_u32
      @given = 0_u32
      @full = false
    end

    @[AlwaysInline]
    protected def digit(d : UInt8) : Nil
      open
      return if @full
      i = @size - 1
      v = @values[i].to_u32 &* 10 &+ d
      @values[i] = v > 0xffff ? 0xffff_u16 : v.to_u16
      @given |= 1_u32 << i
    end

    # A `;` (*sub* false) or `:` (*sub* true) starts the next parameter.
    @[AlwaysInline]
    protected def separator(sub : Bool) : Nil
      open
      if @size == MAX
        @full = true
        return
      end
      @values[@size] = 0_u16
      @subs |= 1_u32 << @size if sub
      @size += 1
    end

    private def open : Nil
      return unless @size == 0
      @values[0] = 0_u16
      @size = 1
    end

    def empty? : Bool
      @size == 0
    end

    # Returns parameter *i*, *default* when missing or 0.
    def [](i : Int32, default : Int32 = 0) : Int32
      return default if i >= @size
      v = @values[i].to_i32
      v == 0 ? default : v
    end

    # Returns parameter *i* as written (0 when omitted), nil past the end.
    def raw(i : Int32) : Int32?
      @values[i].to_i32 if i < @size
    end

    # Returns whether parameter *i* has digits.
    def given?(i : Int32) : Bool
      i < @size && @given.bit(i) == 1
    end

    # Returns whether parameter *i* is a sub-parameter of the one before.
    def sub?(i : Int32) : Bool
      i < @size && @subs.bit(i) == 1
    end

    # Yields each parameter, an omitted one as 0.
    def each(& : Int32 ->) : Nil
      @size.times { |i| yield @values[i].to_i32 }
    end

    # Yields the index of each top-level parameter and the number of
    # sub-parameters after it.
    def each_group(& : Int32, Int32 ->) : Nil
      i = 0
      while i < @size
        n = 0
        while sub?(i + n + 1)
          n += 1
        end
        yield i, n
        i += n + 1
      end
    end

    # Writes the parameters as they were sent.
    def to_s(io : IO) : Nil
      @size.times do |i|
        io << (sub?(i) ? ':' : ';') if i > 0
        io << @values[i] if given?(i)
      end
    end
  end
end
