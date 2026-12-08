require "base64"
require "random/secure"

class TermUtil::Terminal
  # A program's request to read the clipboard (OSC 5522); answer it with
  # `Terminal#clipboard_read_reply`. *mimes* are the MIME types it wants,
  # `.` for the list of types on offer; *name* and *password* are what it
  # gave to identify itself.
  record ClipboardRead, mimes : Array(String), primary : Bool, id : String, name : String, password : String

  # The MIME type that asks for the list of types (OSC 5522).
  private TARGETS_MIME = "."
  # The MIME types the terminal reads and writes as text.
  private TEXT_MIMES = {"text/plain", "text/plain;charset=utf-8", "UTF8_STRING", "STRING", "TEXT"}
  # The most bytes one OSC 5522 data reply carries.
  private CLIPBOARD_CHUNK = 4096
  # The most bytes a write request may hold.
  private CLIPBOARD_LIMIT = 64 * 1024 * 1024

  # A write request in flight: its location, id and the data per MIME type.
  private class ClipboardWrite
    getter primary : Bool
    getter id : String
    getter data = {} of String => IO::Memory
    getter aliases = {} of String => String
    property size = 0

    def initialize(@primary : Bool, @id : String)
    end
  end

  @clipboard_write : ClipboardWrite? = nil
  # One-time passwords of paste events, with the text pasted.
  @paste_grants = {} of String => String

  # OSC 5522 (kitty clipboard): `metadata[;payload]`, metadata `key=value`
  # records joined by `:`.
  private def osc_clipboard_mime(arg : String) : Nil
    meta, _, payload = arg.partition(';')
    m = {} of String => String
    meta.split(':').each do |rec|
      k, eq, v = rec.partition('=')
      return if eq.empty?
      m[k] = v
    end
    type = m["type"]? || ""
    begin
      {"mime", "name", "pw"}.each { |k| m[k] = String.new(Base64.decode(m[k])) if m.has_key?(k) }
    rescue Base64::Error
      clipboard_write_status(@clipboard_write, "EINVAL", abort: true) if type.in?("wdata", "walias")
      return
    end
    case type
    when "read"  then clipboard_read(m, payload)
    when "write" then clipboard_write_start(m)
    when "walias"
      return unless w = @clipboard_write
      mime = m["mime"]? || ""
      aliases = decode_words(payload)
      return clipboard_write_status(w, "EINVAL", abort: true) if mime.empty? || aliases.nil?
      aliases.each { |a| w.aliases[a] = mime }
    when "wdata"
      return unless w = @clipboard_write
      mime = m["mime"]? || ""
      return clipboard_write_commit(w) if mime.empty?
      bytes = Base64.decode(payload) rescue return clipboard_write_status(w, "EINVAL", abort: true)
      w.size += bytes.size
      return clipboard_write_status(w, "EFBIG", abort: true) if w.size > CLIPBOARD_LIMIT
      (w.data[mime] ||= IO::Memory.new).write(bytes)
    end
  end

  private def decode_words(payload : String) : Array(String)?
    String.new(Base64.decode(payload)).split
  rescue Base64::Error
    nil
  end

  private def clipboard_read(m : Hash(String, String), payload : String) : Nil
    return unless mimes = decode_words(payload)
    read = ClipboardRead.new(mimes, m["loc"]? == "primary", sanitize_id(m["id"]? || ""), m["name"]? || "", m["pw"]? || "")
    if text = @paste_grants.delete(read.password)
      clipboard_read_reply(read, text)
    else
      @events << Event::ClipboardRead.new(read)
    end
  end

  # Answers *read* with the clipboard *text*; nil refuses it.
  def clipboard_read_reply(read : ClipboardRead, text : String?) : Nil
    return read_response(read, "EPERM") unless text
    read_response(read, "OK")
    read.mimes.each do |mime|
      if mime == TARGETS_MIME
        offered = text.empty? ? "" : "#{TEXT_MIMES.first}\n"
        read_response(read, "DATA", mime, offered.to_slice)
      elsif mime.in?(TEXT_MIMES)
        bytes = text.to_slice
        bytes.each_slice(CLIPBOARD_CHUNK) { |chunk| read_response(read, "DATA", mime, Slice.new(chunk.to_unsafe, chunk.size)) }
      end
    end
    read_response(read, "DONE")
  end

  private def read_response(read : ClipboardRead, status : String, mime : String = "",
                            payload : Bytes = Bytes.empty, password : String = "") : Nil
    osc_reply(false) do |io|
      io << "5522;type=read:status=" << status
      io << ":loc=primary" if status == "OK" && read.primary
      io << ":id=" << read.id unless read.id.empty?
      io << ":mime=" << Base64.strict_encode(mime) unless mime.empty?
      io << ":pw=" << Base64.strict_encode(password) unless password.empty?
      io << ';' << Base64.strict_encode(payload) unless payload.empty?
    end
  end

  private def clipboard_write_start(m : Hash(String, String)) : Nil
    @clipboard_write = ClipboardWrite.new(m["loc"]? == "primary", sanitize_id(m["id"]? || ""))
  end

  # Ends the write: the text it holds goes out as an `Event::Clipboard`.
  private def clipboard_write_commit(w : ClipboardWrite) : Nil
    @clipboard_write = nil
    w.aliases.each { |a, src| w.data[a] ||= w.data[src] if w.data.has_key?(src) }
    key = TEXT_MIMES.find { |t| w.data.has_key?(t) } || w.data.each_key.find(&.starts_with?("text/"))
    text = key.try { |k| w.data[k].to_s }
    @events << Event::Clipboard.new(w.primary ? "p" : "c", text.scrub) if text
    clipboard_write_status(w, "DONE")
  end

  private def clipboard_write_status(w : ClipboardWrite?, status : String, abort : Bool = false) : Nil
    return unless w
    @clipboard_write = nil if abort
    osc_reply(false) do |io|
      io << "5522;type=write:status=" << status
      io << ":id=" << w.id unless w.id.empty?
    end
  end

  # Keeps the characters kitty allows in an id.
  private def sanitize_id(id : String) : String
    id.each_char.select { |c| c.ascii_alphanumeric? || c.in?('-', '_', '+', '.') }.first(256).join
  end

  # Mode 5522: tells the program text was pasted and hands it a one-time
  # password to read it with, instead of typing it.
  private def paste_event(text : String) : Nil
    password = Random::Secure.urlsafe_base64(16)
    @paste_grants.shift if @paste_grants.size >= 8
    @paste_grants[password] = text
    read = ClipboardRead.new([TARGETS_MIME], false, "", "", "")
    read_response(read, "OK", password: password)
    read_response(read, "DATA", TARGETS_MIME, "#{TEXT_MIMES.first}\n".to_slice, password)
    read_response(read, "DONE", password: password)
  end

  # Sends the program a kitty file transfer response (OSC 5113): *command*
  # is everything after `5113;`.
  def file_transfer_reply(command : String) : Nil
    osc_reply(false) { |io| io << "5113;" << command }
  end

  private def clear_clipboard_state : Nil
    @clipboard_write = nil
    @paste_grants.clear
  end
end
