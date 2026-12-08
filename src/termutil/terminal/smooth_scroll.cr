class TermUtil::Terminal
  # :nodoc:
  # A rectangle of the screen scrolled by pixels (OSC 2254): its cells
  # move by whole lines (rows, or columns when not `vertical?`) and it is
  # drawn shifted by `#offset` pixels, down or right when positive. The
  # lines that moved out are kept on each side, nearest last, up to
  # `#capacity`.
  class SmoothRegion
    getter id : Int32
    getter x : Int32
    getter y : Int32
    getter w : Int32
    getter h : Int32
    getter? vertical : Bool
    getter capacity : Int32
    getter? private_overflow : Bool
    # Rows of the region pushed into the history (the scrollback region).
    getter? scrollback : Bool
    property offset = 0
    property position : Int64
    property steps : Int64
    property pushed = 0
    getter before = [] of Page
    getter after = [] of Page

    def initialize(@id, @x, @y, @w, @h, @vertical, @capacity, @private_overflow, @scrollback, @position, @steps)
    end

    # Returns the number of lines across the region.
    def lines : Int32
      @vertical ? @h : @w
    end

    def discard : Nil
      @before.clear
      @after.clear
      @pushed = 0
      @offset = 0
    end

    # Returns whether the rows *top*..*bottom*, columns *left*..*right*
    # touch the region.
    def touches?(top : Int32, bottom : Int32, left : Int32, right : Int32) : Bool
      top <= @y + @h - 1 && bottom >= @y && left <= @x + @w - 1 && right >= @x
    end

    # Returns the line drawn in the gap the offset opens: the one before
    # the region when the offset is positive, after it when negative; nil
    # when there is none (the gap is blank). *history* gives the newest
    # history row of the scrollback region.
    def edge(history : Ref?) : Ref?
      if @offset > 0
        return history if @scrollback && @pushed > 0
        @before.last?.try { |p| Ref.new(p, 0) }
      elsif @offset < 0
        @after.last?.try { |p| Ref.new(p, 0) }
      end
    end
  end

  # Scrolled regions (OSC 2254) a screen holds at most; the query reply
  # reports it as `n`.
  SMOOTH_MAX           =              4
  private SMOOTH_LIMIT = 2147483647_i64
  private SMOOTH_KEYS  = "aixywhokpdPe"
  # The keys each action takes, besides `a` and `i`.
  private SMOOTH_ACTION_KEYS = {"d" => "xywhokpP", "s" => "dP", "r" => "", "q" => ""}

  @smooth = [] of SmoothRegion
  @smooth_screen : Screen? = nil
  @smooth_cell = {0, 0}

  # :nodoc:
  # Returns the smooth scroll regions, brought up to date with what the
  # screen did since.
  def smooth_regions : Array(SmoothRegion)
    smooth_sync
    @smooth
  end

  # :nodoc:
  # Returns the newest history row, drawn above a scrollback region.
  def smooth_history_edge : Ref?
    list = main.list
    return unless list.history > 0
    list.offset(list[0], -1)
  end

  # OSC 2254: `a=d` defines a region, `a=s` scrolls it, `a=r` removes it
  # (or all), `a=q` queries.
  private def osc_smooth(arg : String, bell : Bool) : Nil
    keys = smooth_parse(arg) || return
    smooth_sync
    case keys['a']?
    when "d" then smooth_define(keys)
    when "s" then smooth_scroll(keys)
    when "r" then smooth_remove(keys)
    when "q" then smooth_query(keys, bell)
    end
  end

  # Splits `k=v:k=v`; nil when a key is unknown, repeated or malformed.
  private def smooth_parse(arg : String) : Hash(Char, String)?
    keys = {} of Char => String
    arg.split(':', remove_empty: true).each do |kv|
      return unless kv.size >= 3 && kv[1] == '='
      k = kv[0]
      return unless SMOOTH_KEYS.includes?(k) && !keys.has_key?(k)
      v = kv[2..]
      ok = case k
           when 'a' then v.in?("d", "s", "r", "q")
           when 'o' then v.in?("v", "h")
           when 'p' then v.in?("0", "1")
           when 'e' then v.size == 1 && v[0].ascii_letter?
           when 'P', 'd'
             (n = v.to_i64?) && n.abs <= SMOOTH_LIMIT
           when 'k' then (n = v.to_i?) && n > 0
           else          (n = v.to_i?) && n >= 0
           end
      return unless ok
      keys[k] = v
    end
    keys.has_key?('a') ? keys : nil
  end

  private def smooth_int(keys : Hash(Char, String), k : Char, default : Int32) : Int32
    keys[k]?.try(&.to_i) || default
  end

  private def smooth_define(keys : Hash(Char, String)) : Nil
    return unless (id = keys['i']?.try(&.to_i)) && id > 0
    screen = main
    x = smooth_int(keys, 'x', 1) - 1
    y = smooth_int(keys, 'y', 1) - 1
    return if x < 0 || y < 0 || x >= screen.cols || y >= screen.rows
    w = smooth_int(keys, 'w', 0)
    h = smooth_int(keys, 'h', 0)
    w = screen.cols - x if w == 0
    h = screen.rows - y if h == 0
    return if x + w > screen.cols || y + h > screen.rows
    vertical = keys['o']? != "h"
    cw, ch = @cell_pixels
    size = vertical ? ch : cw
    pos = keys['P']?.try(&.to_i64) || 0_i64
    return unless size > 0 && pos % size == 0
    old = @smooth.index { |r| r.id == id }
    return if old.nil? && @smooth.size >= SMOOTH_MAX
    priv = keys['p']? == "1"
    cap = smooth_int(keys, 'k', 1).clamp(1, vertical ? h : w)
    back = vertical && !priv && x == 0 && y == 0 && w == screen.cols &&
           !@modes[Mode::AltScreen] && screen.list.history_limit > 0
    region = SmoothRegion.new(id, x, y, w, h, vertical, cap, priv, back, pos, pos // size)
    if old
      @smooth[old].discard
      @smooth[old] = region
    else
      @smooth << region
    end
    @smooth_screen = screen
    @smooth_cell = @cell_pixels
    screen.smooth_edits ||= SmoothEdits.new
    damage
  end

  private def smooth_scroll(keys : Hash(Char, String)) : Nil
    return unless id = keys['i']?.try(&.to_i)
    return unless region = @smooth.find { |r| r.id == id }
    h = (region.vertical? ? @cell_pixels[1] : @cell_pixels[0]).to_i64
    r = region.offset.to_i64
    if target = keys['P']?.try(&.to_i64)
      p = region.position
      s = region.steps
      up = -((-target) // h)
      down = target // h
      s1 = if target > p
             up
           elsif target < p
             down
           else
             s >= up ? up : down
           end
      n = s1 - s
      region.steps = s1
      region.offset = (s1 * h - target).to_i
      region.position = target
    else
      d = keys['d']?.try(&.to_i64) || 0_i64
      m = r - d
      n = if d > 0
            m < 0 ? -(m // h) : 0_i64
          else
            m > 0 ? -(-((-m) // h)) : 0_i64
          end
      region.offset = (m + n * h).to_i
      region.position = (region.position + d).clamp(-SMOOTH_LIMIT, SMOOTH_LIMIT)
      region.steps += n
    end
    smooth_move(region, n)
    damage
  end

  # Moves the cells of *region* *n* lines up or left (down or right when
  # negative), keeping the lines that leave and taking back those kept on
  # the side they come from.
  private def smooth_move(region : SmoothRegion, n : Int64) : Nil
    return if n == 0
    screen = main
    fwd = n > 0
    from = fwd ? region.after : region.before
    cap = region.scrollback? && !fwd ? region.pushed : from.size
    steps = Math.min(n.abs, (region.lines + cap + region.capacity).to_i64).to_i
    x, y, w, h = region.x, region.y, region.w, region.h
    v = region.vertical?
    first = v ? y : x
    last = first + region.lines - 1
    steps.times do
      if fwd
        if region.scrollback?
          incoming = region.after.pop?
          screen.push_history(h)
          region.pushed += 1
          screen.load_line(v, x, y, w, h, last, incoming)
          next
        end
        smooth_keep(region.before, screen.save_line(v, x, y, w, h, first), region.capacity)
        incoming = region.after.pop?
        screen.shift_line(v, x, y, w, h, true)
        screen.load_line(v, x, y, w, h, last, incoming)
      else
        smooth_keep(region.after, screen.save_line(v, x, y, w, h, last), region.capacity)
        if region.scrollback? && region.pushed > 0
          region.pushed -= 1
          next if screen.pull_history(h)
          region.pushed = 0
        end
        incoming = region.before.pop?
        screen.shift_line(v, x, y, w, h, false)
        screen.load_line(v, x, y, w, h, first, incoming)
      end
    end
  end

  private def smooth_keep(side : Array(Page), line : Page, capacity : Int32) : Nil
    side << line
    side.shift if side.size > capacity
  end

  private def smooth_remove(keys : Hash(Char, String)) : Nil
    if id = keys['i']?.try(&.to_i)
      @smooth.reject! { |r| r.id == id }
    else
      @smooth.clear
    end
    damage
    smooth_detach if @smooth.empty?
  end

  private def smooth_query(keys : Hash(Char, String), bell : Bool) : Nil
    if e = keys['e']?
      osc_reply(bell) do |io|
        io << "2254;a=q"
        next unless used = SMOOTH_ACTION_KEYS[e]?
        io << ":e=" << e
        keys.each do |k, v|
          next unless used.includes?(k) && !smooth_default?(e, k, v)
          io << ':' << k << '=' << v
        end
      end
    elsif (id = keys['i']?.try(&.to_i)) && id > 0
      region = @smooth.find { |r| r.id == id }
      osc_reply(bell) do |io|
        io << "2254;a=q:i=" << id
        if region
          io << ":P=" << region.position << ":r=" << region.offset
          kept = region.scrollback? ? Math.min(region.pushed, main.list.history) : region.before.size
          io << ":b=" << kept
          io << ":f=" << region.after.size
        end
      end
    else
      osc_reply(bell) { |io| io << "2254;a=q:n=" << SMOOTH_MAX }
    end
  end

  private def smooth_default?(action : String, k : Char, v : String) : Bool
    case k
    when 'x', 'y', 'k'      then v.to_i? == 1
    when 'w', 'h', 'p', 'd' then v.to_i? == 0
    when 'o'                then v == "v"
    when 'P'                then action != "s" && v.to_i64? == 0
    else                         false
    end
  end

  # Applies what the screen did since the last look: scrolling or
  # editing under a region discards its kept lines and resets its offset.
  private def smooth_sync : Nil
    return if @smooth.empty?
    screen = @smooth_screen
    if screen.nil? || !screen.same?(main) || @smooth_cell != @cell_pixels
      smooth_clear
      return
    end
    edits = screen.smooth_edits || return
    return if edits.empty?
    @smooth.each do |r|
      if edits.wiped?
        r.discard
        next
      end
      if edits.pushed > 0
        if r.scrollback?
          ch = @cell_pixels[1].to_i64
          r.position = (r.position + ch * edits.pushed).clamp(-SMOOTH_LIMIT, SMOOTH_LIMIT)
          r.steps += edits.pushed
          r.pushed += edits.pushed
          r.after.clear
          r.offset = 0 if r.offset < 0
        else
          r.discard
          next
        end
      end
      if edits.spans.any? { |s| r.touches?(*s) }
        r.discard
        next
      end
      r.discard if !r.vertical? && edits.rows.any? { |y| r.y <= y < r.y + r.h }
    end
    edits.clear
  end

  # Removes every region: on RIS, DECSTR, switching screens and resizing.
  private def smooth_clear : Nil
    return if @smooth.empty? && @smooth_screen.nil?
    @smooth.clear
    smooth_detach
    damage
  end

  private def smooth_detach : Nil
    @smooth_screen.try &.smooth_edits = nil
    @smooth_screen = nil
  end
end
