require "base64"
require "uri"

class TermUtil::Terminal
  # The actions a drag and drop allows.
  @[Flags]
  enum DragAction
    Copy = 1
    Move = 2
  end

  # Returns whether the program takes drops (OSC 72 `t=a`).
  getter? accepts_drops = false
  # Returns whether the program starts drags (OSC 72 `t=o:x=1`).
  getter? offers_drags = false

  # The most bytes one OSC 72 data reply carries before base64.
  private DND_CHUNK = 3072
  # The most bytes the program may pre-send for a drag.
  private DND_LIMIT = 64 * 1024 * 1024
  # The most data requests a drop queues.
  private DND_REQUESTS = 32
  # The most directory handles a drop holds.
  private DND_HANDLES = 64

  # A program's request for drop data: a MIME type (*x*), an entry of the
  # URI list (*x*, *y*) or an entry of a directory handle (*handle*, *x*).
  private record DropRequest, x : Int32, y : Int32? = nil, handle : Int32? = nil

  # A drag the program offers: its types, actions, pre-sent data and the
  # requests waiting for the program's data.
  private class DragOut
    getter mimes : Array(String)
    getter actions : DragAction
    getter presend = {} of Int32 => IO::Memory
    getter present = Set(Int32).new
    getter pending = {} of Int32 => {IO::Memory, Proc(Bytes?, Nil)}
    property? started = false
    property size = 0

    def initialize(@mimes : Array(String), @actions : DragAction)
    end
  end

  @dnd_id : String? = nil
  # The first chunk's metadata of a chunked command, and its text payload.
  @dnd_chunk : Hash(String, String)? = nil
  @dnd_text = IO::Memory.new
  # Drops: the types last sent with `t=m`, the drop's types, the request
  # queue, whether the head waits for `#drop_data`, the URI list read and
  # the directory handles.
  @drop_hover = false
  @drop_sent_mimes : Array(String)? = nil
  @drop_chosen = [] of String
  @dropped = false
  @drop_mimes = [] of String
  @drop_queue = Deque(DropRequest).new
  @drop_waiting = false
  @drop_uris : Array(String)? = nil
  @drop_handles = {} of Int32 => {String, Array(String)}
  @drop_next_handle = 2
  @drop_remote = false
  # Drags: the gesture in progress and the offered drag.
  @drag_gesture = false
  @drag_out : DragOut? = nil

  # Tells the program a drag of *mimes* allowing *actions* is over cell
  # *x*, *y* (pixel *px*, *py*); it answers with `Event::DropAccept`.
  def drag_over(x : Int32, y : Int32, px : Int32, py : Int32, mimes : Array(String), actions : DragAction) : Nil
    return unless @accepts_drops
    unless @drop_hover
      drop_reset
      @drop_hover = true
    end
    list = mimes == @drop_sent_mimes ? nil : mimes.join(' ')
    @drop_sent_mimes = mimes
    dnd_send("t=m:x=#{x.clamp(0, nil)}:y=#{y.clamp(0, nil)}:X=#{px.clamp(0, nil)}:Y=#{py.clamp(0, nil)}:o=#{actions.value & 3}", list)
  end

  # Tells the program the drag left without a drop.
  def drag_leave : Nil
    return unless @drop_hover
    @drop_hover = false
    drop_reset
    dnd_send("t=m:x=-1:y=-1") if @accepts_drops
  end

  # Tells the program data of *mimes* was dropped on cell *x*, *y*; it
  # reads it through `Event::DropRead` and ends with `Event::DropFinish`.
  def drop(x : Int32, y : Int32, px : Int32, py : Int32, mimes : Array(String), actions : DragAction) : Nil
    return unless @accepts_drops
    drop_reset
    @drop_hover = false
    @dropped = true
    @drop_mimes = mimes
    dnd_send("t=M:x=#{x.clamp(0, nil)}:y=#{y.clamp(0, nil)}:X=#{px.clamp(0, nil)}:Y=#{py.clamp(0, nil)}:o=#{actions.value & 3}",
      mimes.join(' '))
  end

  # Answers the latest `Event::DropRead` with *data*, nil when it could
  # not be read.
  def drop_data(data : Bytes?) : Nil
    return unless @drop_waiting && (request = @drop_queue.first?)
    @drop_waiting = false
    @drop_queue.shift
    if data
      mime = @drop_mimes[request.x - 1]
      if mime == "text/uri-list"
        @drop_uris = String.new(data).split('\n').map(&.strip).reject { |l| l.empty? || l.starts_with?('#') }
      end
      dnd_data("t=r#{@drop_remote && mime == "text/uri-list" ? ":X=1" : ""}:x=#{request.x}", data)
    else
      dnd_send("t=R:x=#{request.x}", "EIO")
    end
    drop_next
  end

  # Tells the program the user started dragging from cell *x*, *y*
  # (pixel *px*, *py*) with a button held; returns false when the program
  # offers no drags. The program answers with `Event::DragStart`.
  def drag_gesture(x : Int32, y : Int32, px : Int32, py : Int32) : Bool
    return false unless @offers_drags
    @drag_gesture = true
    @drag_out = nil
    dnd_send("t=o:x=#{x.clamp(0, nil)}:y=#{y.clamp(0, nil)}:X=#{px.clamp(0, nil)}:Y=#{py.clamp(0, nil)}")
    true
  end

  # Ends the drag gesture: the button was released.
  def drag_gesture_end : Nil
    @drag_gesture = false
  end

  # Answers `Event::DragStart`: whether the drag started.
  def drag_started(ok : Bool) : Nil
    return unless drag = @drag_out
    if ok
      drag.started = true
      dnd_send("t=E", "OK")
    else
      @drag_out = nil
      dnd_send("t=E", "EPERM")
    end
  end

  # Tells the program which of its types the target would take, nil for none.
  def drag_target(mime : String?) : Nil
    return unless (drag = @drag_out) && drag.started?
    index = mime.try { |m| drag.mimes.index(m) }
    dnd_send(index ? "t=e:x=1:y=#{index}" : "t=e:x=1")
  end

  # Tells the program the action the target chose.
  def drag_action(action : DragAction) : Nil
    return unless (drag = @drag_out) && drag.started?
    dnd_send("t=e:x=2:o=#{action.move? ? 2 : 1}")
  end

  # Tells the program its drag was dropped.
  def drag_dropped : Nil
    return unless (drag = @drag_out) && drag.started?
    dnd_send("t=e:x=3")
  end

  # Tells the program its drag is over, *cancelled* or not.
  def drag_finished(cancelled : Bool) : Nil
    return unless (drag = @drag_out) && drag.started?
    dnd_send("t=e:x=4:y=#{cancelled ? 1 : 0}")
    drag_abort
  end

  # Gets the data of the program's drag as *mime*, from what it pre-sent or
  # by asking it, and calls *block* with it, nil when it fails.
  def drag_request(mime : String, &block : Bytes? ->) : Nil
    drag = @drag_out
    index = drag.try &.mimes.index(mime)
    return block.call(nil) unless drag && drag.started? && index
    if drag.present.includes?(index)
      return block.call(drag.presend[index].to_slice)
    end
    drag.pending[index]?.try { |(_, b)| b.call(nil) }
    drag.pending[index] = {IO::Memory.new, block}
    dnd_send("t=e:x=5:y=#{index}")
  end

  # OSC 72 (kitty drag and drop): `metadata[;payload]`.
  private def osc_dnd(arg : String) : Nil
    meta, _, payload = arg.partition(';')
    m = {} of String => String
    meta.split(':') do |rec|
      k, eq, v = rec.partition('=')
      return if eq.empty?
      m[k] = v
    end
    more = m["m"]? == "1"
    if first = @dnd_chunk
      m = first
    else
      @dnd_text.clear
    end
    @dnd_chunk = more ? m : nil
    m["i"]?.try { |id| @dnd_id = id.to_u32? ? id : nil }
    case m["t"]?
    when "a", "o" # mime lists or machine ids: gathered across chunks
      @dnd_text << payload
      return if more
      text = @dnd_text.to_s
      m["t"] == "a" ? dnd_accept(m, text) : dnd_offer(m, text)
    when "A"
      @accepts_drops = false
      drag_leave
      drop_reset
    when "m" then dnd_choose(m, payload)
    when "r" then dnd_request(m)
    when "p" then dnd_presend(m, payload, more)
    when "P" then dnd_start(m)
    when "e" then dnd_client_data(m, payload, more)
    when "E" then dnd_client_error(m, payload)
    when "q" then dnd_send("t=q", "")
    end
  end

  private def dnd_accept(m : Hash(String, String), text : String) : Nil
    @accepts_drops = true
    @drop_remote = text.strip != machine_id if m["x"]? == "1"
  end

  private def dnd_offer(m : Hash(String, String), text : String) : Nil
    case m["x"]?
    when "1" then @offers_drags = true
    when "2"
      @offers_drags = false
      drag_abort
    else
      return unless m["o"]?
      unless @drag_gesture && @offers_drags
        return dnd_send("t=E", "EPERM")
      end
      mimes = text.split(' ', remove_empty: true)
      return dnd_send("t=E", "EINVAL") if mimes.empty?
      actions = DragAction.new(m["o"].to_i? || 1) & (DragAction::Copy | DragAction::Move)
      @drag_out = DragOut.new(mimes, actions.none? ? DragAction::Copy : actions)
    end
  end

  # The program's answer to `t=m`: the action and types it would take.
  private def dnd_choose(m : Hash(String, String), payload : String) : Nil
    return unless @accepts_drops && (@drop_hover || @dropped)
    @drop_chosen = payload.split(' ', remove_empty: true) unless payload.empty?
    action = DragAction.new((m["o"]?.try(&.to_i?) || 0) & 3)
    @events << Event::DropAccept.new(@drop_chosen.dup, action)
  end

  private def dnd_request(m : Hash(String, String)) : Nil
    x = m["x"]?.try(&.to_i?)
    handle = m["Y"]?.try(&.to_i?)
    if x.nil? && handle.nil?
      return unless @dropped
      action = DragAction.new((m["o"]?.try(&.to_i?) || 0) & 3)
      drop_reset
      @events << Event::DropFinish.new(action)
      return
    end
    if handle && x.nil?
      @drop_handles.delete(handle)
      return
    end
    request = DropRequest.new(x.not_nil!, m["y"]?.try(&.to_i?), handle)
    return drop_error(request, "EPERM") unless @dropped
    if @drop_queue.size >= DND_REQUESTS
      drop_error(request, "EMFILE")
      drop_reset
      @events << Event::DropFinish.new(DragAction::None)
      return
    end
    @drop_queue << request
    drop_next if @drop_queue.size == 1
  end

  # Serves the queue's head: reads in the drop through `Event::DropRead`,
  # files and directories here.
  private def drop_next : Nil
    while (request = @drop_queue.first?) && !@drop_waiting
      if handle = request.handle
        drop_entry(request, handle)
      elsif sub = request.y
        drop_uri(request, sub)
      elsif mime = (@drop_mimes[request.x - 1]? if request.x > 0)
        @drop_waiting = true
        @events << Event::DropRead.new(mime)
        return
      else
        drop_error(request, "ENOENT")
      end
      @drop_queue.shift
    end
  end

  # Sends entry *sub* of the URI list: a file, a symlink or a directory.
  private def drop_uri(request : DropRequest, sub : Int32) : Nil
    return drop_error(request, "EPERM") if @drag_out.try(&.started?)
    return drop_error(request, "EINVAL") unless uris = @drop_uris
    return drop_error(request, "ENOENT") unless sub > 0 && (uri = uris[sub - 1]?)
    parsed = URI.parse(uri) rescue nil
    return drop_error(request, "EUNKNOWN") unless parsed && parsed.scheme == "file"
    drop_path(request, URI.decode(parsed.path), "t=r:x=#{request.x}:y=#{sub}")
  end

  # Sends entry *x* of directory *handle*.
  private def drop_entry(request : DropRequest, handle : Int32) : Nil
    return drop_error(request, "EINVAL") unless dir = @drop_handles[handle]?
    return drop_error(request, "ENOENT") unless request.x > 0 && (name = dir[1][request.x - 1]?)
    drop_path(request, File.join(dir[0], name), "t=r:Y=#{handle}:x=#{request.x}")
  end

  private def drop_path(request : DropRequest, path : String, keys : String) : Nil
    info = File.info(path, follow_symlinks: false)
    if info.symlink?
      dnd_data("#{keys}:X=1", File.readlink(path).to_slice)
    elsif info.directory?
      return drop_error(request, "ENOMEM") if @drop_handles.size >= DND_HANDLES
      entries = Dir.children(path).sort!
      handle = @drop_next_handle
      @drop_next_handle += 1
      @drop_handles[handle] = {path, entries}
      dnd_data("#{keys}:X=#{handle}", entries.join('\0').to_slice)
    elsif info.file?
      return drop_error(request, "EIO") if info.size > DND_LIMIT
      dnd_data(keys, File.read(path).to_slice)
    else
      drop_error(request, "EINVAL")
    end
  rescue File::NotFoundError
    drop_error(request, "ENOENT")
  rescue File::AccessDeniedError
    drop_error(request, "EPERM")
  rescue File::Error | IO::Error
    drop_error(request, "EIO")
  end

  private def drop_error(request : DropRequest, name : String) : Nil
    keys = if handle = request.handle
             "Y=#{handle}:x=#{request.x}"
           elsif sub = request.y
             "x=#{request.x}:y=#{sub}"
           else
             "x=#{request.x}"
           end
    dnd_send("t=R:#{keys}", name)
  end

  # Forgets the drop session: its types, requests, URI list and handles.
  private def drop_reset : Nil
    @dropped = false
    @drop_mimes = [] of String
    @drop_sent_mimes = nil
    @drop_chosen = [] of String
    @drop_queue.clear
    @drop_waiting = false
    @drop_uris = nil
    @drop_handles.clear
  end

  private def dnd_presend(m : Hash(String, String), payload : String, more : Bool) : Nil
    return unless (drag = @drag_out) && !drag.started?
    index = m["x"]?.try(&.to_i?) || return
    return if index < 0 # drag images are not shown
    return unless index < drag.mimes.size
    bytes = dnd_decode(payload)
    drag.size += bytes.size
    if drag.size > DND_LIMIT
      @drag_out = nil
      return dnd_send("t=E", "EFBIG")
    end
    (drag.presend[index] ||= IO::Memory.new).write(bytes)
    drag.present << index unless more
  end

  private def dnd_start(m : Hash(String, String)) : Nil
    return unless m["x"]? == "-1"
    drag = @drag_out
    return dnd_send("t=E", "EINVAL") unless drag && !drag.started?
    @events << Event::DragStart.new(drag.mimes.dup, drag.actions)
  end

  private def dnd_client_data(m : Hash(String, String), payload : String, more : Bool) : Nil
    drag = @drag_out
    return dnd_misordered unless drag && drag.started?
    index = m["y"]?.try(&.to_i?) || return
    return unless entry = drag.pending[index]?
    entry[0].write(dnd_decode(payload))
    return if more
    drag.pending.delete(index)
    entry[1].call(entry[0].to_slice)
  end

  private def dnd_client_error(m : Hash(String, String), payload : String) : Nil
    drag = @drag_out
    return dnd_misordered unless drag && drag.started?
    index = m["y"]?.try(&.to_i?)
    if index.nil? || index < 0
      drag_abort
    elsif entry = drag.pending.delete(index)
      entry[1].call(nil)
    end
  end

  # `t=e` or `t=E` before the drag started: refused, the drag dropped.
  private def dnd_misordered : Nil
    @drag_out = nil
    dnd_send("t=E", "EINVAL")
  end

  # Ends the offered drag, failing the requests that wait for data.
  private def drag_abort : Nil
    if drag = @drag_out
      @drag_out = nil
      drag.pending.each_value { |(_, block)| block.call(nil) }
    end
    @drag_gesture = false
  end

  private def dnd_decode(payload : String) : Bytes
    return Bytes.empty if payload.empty?
    padded = payload.size % 4 == 0 ? payload : payload + "=" * (4 - payload.size % 4)
    Base64.decode(padded)
  rescue Base64::Error
    Bytes.empty
  end

  private def dnd_send(meta : String, payload : String? = nil) : Nil
    osc_reply(false) do |io|
      io << "72;" << meta
      @dnd_id.try { |id| io << ":i=" << id }
      io << ';' << payload if payload
    end
  end

  # Sends *data* base64 encoded in chunks, ended by an empty `m=0`.
  private def dnd_data(meta : String, data : Bytes) : Nil
    data.each_slice(DND_CHUNK) { |chunk| dnd_send("#{meta}:m=1", Base64.strict_encode(Slice.new(chunk.to_unsafe, chunk.size))) }
    dnd_send("#{meta}:m=0", "")
  end

  # Forgets drops and drags: on reset.
  private def dnd_clear : Nil
    @accepts_drops = false
    @offers_drags = false
    @drop_hover = false
    @dnd_chunk = nil
    @dnd_id = nil
    drop_reset
    drag_abort
  end

  # The machine id of the drag and drop protocol: `1:` and the hex
  # HMAC-SHA256 of /etc/machine-id keyed by "tty-dnd-protocol-machine-id".
  private def machine_id : String
    @@machine_id ||= begin
      message = (File.read("/etc/machine-id") rescue "").rstrip
      "1:" + hmac_sha256("tty-dnd-protocol-machine-id".to_slice, message.to_slice).hexstring
    end
  end

  @@machine_id : String? = nil

  private def hmac_sha256(key : Bytes, message : Bytes) : Bytes
    block = Bytes.new(64)
    block.copy_from(key.size > 64 ? SHA256.digest(key) : key)
    inner = IO::Memory.new
    outer = IO::Memory.new
    block.each do |b|
      inner.write_byte(b ^ 0x36_u8)
      outer.write_byte(b ^ 0x5c_u8)
    end
    inner.write(message)
    outer.write(SHA256.digest(inner.to_slice))
    SHA256.digest(outer.to_slice)
  end
end
