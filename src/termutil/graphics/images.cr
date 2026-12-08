module TermUtil
  class Terminal
    # A picture a program sent (kitty graphics, sixel or an iTerm2 inline
    # image): straight RGBA, four bytes a pixel, rows top first.
    class Image
      # The state of an animation (kitty `a=a,s=`).
      enum Animation
        # Shows one frame.
        Stopped
        # Plays, and waits at the last frame for more.
        Loading
        # Plays and loops.
        Running
      end

      # Returns the kitty image id, 0 for sixel images.
      getter id : UInt32
      # Returns the number the program chose for it (kitty `I`), 0 when none.
      getter number : UInt32
      # Returns the size in pixels.
      getter width : Int32
      # :ditto:
      getter height : Int32
      # Returns the frames, the root frame first: straight RGBA, rows top
      # first, `width` x `height` each.
      getter frames : Array(Bytes)
      # Returns how long each frame shows while playing, in milliseconds;
      # 0 skips it.
      getter gaps : Array(Int32)
      # Returns the index of the frame shown.
      getter current = 0
      # Returns a number that changes whenever the pixels shown change.
      getter version = 0
      # Returns the state of the animation.
      getter animation = Animation::Stopped
      # Returns the loops played before it stops, 0 for no end.
      getter loops = 0

      @loop = 0
      # When the frame shown came up, in `TermUtil.now_ms` milliseconds.
      @shown_at : Float64? = nil

      # An image of *width* x *height* *pixels* with kitty id *id* and
      # number *number* (0: sixel, none).
      def initialize(@id : UInt32, @number : UInt32, @width : Int32, @height : Int32, pixels : Bytes)
        @frames = [pixels]
        @gaps = [0]
      end

      # Returns the pixels of the frame shown.
      def pixels : Bytes
        @frames[@current]
      end

      # Returns the bytes the image holds.
      def bytesize : Int32
        @frames.sum(&.size)
      end

      # Returns whether it is an animation that plays now.
      def playing? : Bool
        !@animation.stopped? && @frames.size > 1 && @gaps.any?(&.> 0) && (@loops == 0 || @loop < @loops)
      end

      protected def animation=(state : Animation) : Nil
        @shown_at = nil if @animation.stopped?
        @animation = state
        @loop = 0
      end

      protected def loops=(@loops : Int32) : Nil
      end

      # Adds *pixels* as the last frame, shown for *gap* ms.
      protected def add_frame(pixels : Bytes, gap : Int32) : Nil
        @frames << pixels
        @gaps << gap
      end

      # Replaces frame *index* with *pixels*.
      protected def set_frame(index : Int32, pixels : Bytes) : Nil
        @frames[index] = pixels
        @version &+= 1 if index == @current
      end

      protected def set_gap(index : Int32, gap : Int32) : Nil
        @gaps[index] = gap
      end

      # Removes frame *index*; the frame shown stays when it can.
      protected def delete_frame(index : Int32) : Nil
        @frames.delete_at(index)
        @gaps.delete_at(index)
        if @current >= @frames.size
          show(@frames.size - 1)
        elsif @current > index
          @current -= 1
        elsif @current == index
          show(@current)
        end
      end

      # Shows frame *index*, from *now* on.
      protected def show(index : Int32, now : Float64? = nil) : Nil
        @current = index
        @shown_at = now
        @version &+= 1
      end

      # Moves on to the frame due at *now* (`TermUtil.now_ms`); returns the
      # milliseconds until the next one, nil when it does not play.
      protected def advance(now : Float64) : Float64?
        return nil unless playing?
        shown = @shown_at ||= now
        due = shown + @gaps[@current]
        if now >= due
          loop do
            following = (@current + 1) % @frames.size
            if following == 0
              return nil if @animation.loading?
              @loop += 1
              return nil if @loops > 0 && @loop >= @loops
            end
            @current = following
            break if @gaps[@current] > 0
          end
          show(@current, now)
          due = now + @gaps[@current]
        end
        due - now
      end
    end

    # An image shown on the screen: anchored at a cell, scaled to `#cols`
    # x `#rows` cells.
    class Placement
      getter image : Image
      # Returns the kitty placement id, 0 when none was given.
      getter id : UInt32
      getter cols : Int32
      getter rows : Int32
      # Returns the part of the image shown: x, y, width, height in pixels.
      getter source : {Int32, Int32, Int32, Int32}
      # Returns the offset from the anchor cell's top left, in pixels.
      getter offset : {Int32, Int32}
      # Returns the stacking order; below 0 under the text.
      getter z : Int32
      # Returns true when the image keeps its shape, as large as fits in
      # its cells and centered (iTerm2 inline images), and false when it
      # is stretched over them.
      getter? contain : Bool
      protected getter pin : Pin
      protected getter list : PageList

      protected def initialize(@image : Image, @id : UInt32, @list : PageList, @pin : Pin, @cols : Int32,
                               @rows : Int32, @source : {Int32, Int32, Int32, Int32}, @offset : {Int32, Int32},
                               @z : Int32, @contain : Bool = false)
      end

      # The row index of the anchor in its list.
      protected def index : Int32
        @list.index(@pin.ref)
      end

      protected def col : Int32
        @pin.col
      end

      protected def drop : Nil
        @list.untrack(@pin)
      end
    end

    # An image placed without a place on the screen (kitty `U=1`): it
    # shows in the cells that hold its placeholder character, fitted to
    # `#cols` x `#rows` cells.
    class VirtualPlacement
      getter image : Image
      # Returns the kitty placement id, 0 when none was given.
      getter id : UInt32
      getter cols : Int32
      getter rows : Int32
      # Returns the part of the image shown: x, y, width, height in pixels.
      getter source : {Int32, Int32, Int32, Int32}

      protected def initialize(@image : Image, @id : UInt32, @cols : Int32, @rows : Int32,
                               @source : {Int32, Int32, Int32, Int32})
      end
    end

    # :nodoc:
    # The images a terminal holds and where they show.
    class Graphics
      # Bytes of image data kept before images nothing shows are dropped.
      LIMIT = 320 * 1024 * 1024

      getter images = {} of UInt32 => Image
      getter placements = [] of Placement
      getter virtual = [] of VirtualPlacement
      # Counts changes, for views to know when to draw the images again.
      getter generation = 0
      @next_id = 0x7fff_0000_u32
      @bytes = 0

      def changed : Nil
        @generation &+= 1
      end

      # A fresh image id the program did not choose.
      def new_id : UInt32
        @next_id += 1
        @next_id = 0x7fff_0000_u32 if @next_id == 0
        while @images.has_key?(@next_id)
          @next_id += 1
        end
        @next_id
      end

      # Counts *delta* more bytes for *image*, whose frames changed, and
      # makes room, keeping *image*.
      def grew(image : Image, delta : Int32) : Nil
        @bytes += delta
        evict(image)
        changed
      end

      # Moves the animations that play on to *now* (`TermUtil.now_ms`);
      # returns the milliseconds until the next frame changes, nil when none
      # plays.
      def animate(now : Float64 = TermUtil.now_ms) : Float64?
        wait = nil
        moved = false
        @images.each_value do |img|
          next unless img.playing? && used?(img)
          version = img.version
          next unless left = img.advance(now)
          moved ||= img.version != version
          wait = left if wait.nil? || left < wait
        end
        changed if moved
        wait
      end

      def add(image : Image) : Nil
        if old = @images[image.id]?
          remove_image(old)
        end
        @images[image.id] = image unless image.id == 0
        @bytes += image.bytesize
        evict
        changed
      end

      def by_number(n : UInt32) : Image?
        found = nil
        @images.each_value { |i| found = i if i.number == n && (found.nil? || i.id > found.id) }
        found
      end

      def place_virtual(v : VirtualPlacement) : Nil
        @virtual.reject! { |q| q.image.same?(v.image) && q.id == v.id }
        @virtual << v
        changed
      end

      # Removes the virtual placements the block selects; with *free*, also
      # the images left without placements.
      def delete_virtual(free : Bool, & : VirtualPlacement -> Bool) : Nil
        gone = [] of Image
        @virtual.reject! { |v| (yield v).tap { |hit| gone << v.image if hit } }
        gone.uniq.each { |img| remove_image(img) unless used?(img) } if free
        changed unless gone.empty?
      end

      def place(p : Placement) : Nil
        if p.id != 0
          @placements.reject! do |q|
            same = q.image.same?(p.image) && q.id == p.id
            q.drop if same
            same
          end
        end
        @placements << p
        changed
      end

      # Removes the placements the block selects; with *free*, also the
      # images left without placements.
      def delete(free : Bool, & : Placement -> Bool) : Nil
        gone = [] of Image
        @placements.reject! do |p|
          hit = yield p
          if hit
            p.drop
            gone << p.image
          end
          hit
        end
        if free
          gone.uniq.each { |img| remove_image(img) unless used?(img) }
        end
        changed unless gone.empty?
      end

      # Removes *image* and its placements.
      def remove_image(image : Image) : Nil
        @placements.reject! do |p|
          hit = p.image.same?(image)
          p.drop if hit
          hit
        end
        @virtual.reject!(&.image.same?(image))
        @images.delete(image.id) if @images[image.id]?.try(&.same?(image))
        @bytes -= image.bytesize
        changed
      end

      # Drops everything.
      def clear : Nil
        @placements.each(&.drop)
        @placements.clear
        @virtual.clear
        @images.clear
        @bytes = 0
        changed
      end

      # Drops placements whose rows left the history.
      def prune : Nil
        delete(true) { |p| p.index < p.list.first_shown }
      end

      private def evict(keep : Image? = nil) : Nil
        return if @bytes <= LIMIT
        @images.values.each do |img|
          break if @bytes <= LIMIT
          remove_image(img) unless used?(img) || img.same?(keep)
        end
      end

      private def used?(image : Image) : Bool
        @placements.any?(&.image.same?(image)) || @virtual.any?(&.image.same?(image))
      end
    end

    # :nodoc:
    getter graphics = Graphics.new
    # Returns the size of a cell in pixels, which images are measured in;
    # the embedder sets it.
    property cell_pixels : {Int32, Int32} = {8, 16}

    # Returns the images showing on the screen in view.
    def placements : Array(Placement)
      list = shown_screen.list
      @graphics.placements.select(&.list.same?(list))
    end

    # :nodoc:
    # The row of the view *p* starts on (may be negative or past the
    # bottom) and its column.
    def placement_cell(p : Placement) : {Int32, Int32}
      {p.index - view_top, p.col}
    end

    # Places *image* at the cursor, *cols* x *rows* cells (0: from its
    # pixels), and moves the cursor past it unless *still*. With *contain*
    # the image keeps its shape in those cells.
    private def place_image(image : Image, id : UInt32 = 0_u32, cols : Int32 = 0, rows : Int32 = 0,
                            source : {Int32, Int32, Int32, Int32}? = nil, offset : {Int32, Int32} = {0, 0},
                            z : Int32 = 0, still : Bool = false, contain : Bool = false) : Placement
      cw, ch = @cell_pixels
      src = source || {0, 0, image.width, image.height}
      cols = ((src[2] + offset[0] + cw - 1) // cw) if cols <= 0
      rows = ((src[3] + offset[1] + ch - 1) // ch) if rows <= 0
      cols = Math.max(cols, 1)
      rows = Math.max(rows, 1)
      s = @screen
      c = s.cursor
      p = Placement.new(image, id, s.list, s.list.pin(c.x, c.y), cols, rows, src, offset, z, contain)
      @graphics.place(p)
      unless still
        (rows - 1).times { s.index }
        s.forward(cols) if cols > 0
      end
      damage
      p
    end
  end
end
