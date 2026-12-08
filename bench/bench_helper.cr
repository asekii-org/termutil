require "benchmark"
require "base64"
require "../src/termutil"

module Bench
  WARMUP      = 500.milliseconds
  CALCULATION = 2.seconds

  # One line of each kind of program output the benches feed.
  SAMPLES = {
    "ASCII" => "2026-12-09T00:28:10Z INFO  server: request GET /api/v1/items?page=3 200 OK in 12.3ms\r\n",
    "SGR"   => "\e[1;34mINFO\e[0m \e[38;5;208mworker\e[0m \e[38;2;120;200;80mready\e[0m " \
             "\e[4;3mqueue\e[24;23m=\e[48;2;30;30;30m\e[97m 42 \e[0m \e[2mlatency\e[22m=\e[31m3ms\e[39m\r\n",
    "CJK"       => "漢字とかなの混じった文章を端末に表示するときの幅を計算します。全角文字が多い。\r\n",
    "emoji"     => "\u{1F469}\u{200D}\u{1F4BB} ok \u{1F1F3}\u{1F1F1} \u{1F44B}\u{1F3FD} deploy \u{1F680} done \u{2705} \u{1F389}\r\n",
    "combining" => "e\u{0301} a\u{0308} \u{0915}\u{094D}\u{0937} n\u{0303}o\u{0302} Z\u{0335}a\u{0336}l\u{0337}g\u{0338}o\r\n",
  }

  # Sizes of the text fed in one go, and the size of the chunks it is cut in.
  SIZE   = 1024 * 1024
  CHUNKS = {64, 4096, 65536}

  class_property sink = 0_u64

  # Runs the reports of *job* as one group under *title*. With *bytes*, it
  # also prints the throughput of each report over that many bytes.
  def self.group(title : String, bytes : Int? = nil, & : Benchmark::IPS::Job ->) : Nil
    puts
    puts title
    job = Benchmark.ips(warmup: WARMUP, calculation: CALCULATION) { |j| yield j }
    return unless bytes
    width = job.items.max_of(&.label.size)
    job.items.each do |item|
      puts "#{item.label.rjust(width)} #{(item.mean * bytes / 1_000_000).round(1).to_s.rjust(9)} MB/s"
    end
  end

  def self.keep(value : Int) : Nil
    @@sink &+= value.to_u64!
  end

  def self.keep(value : Bool) : Nil
    @@sink &+= value ? 1_u64 : 0_u64
  end

  def self.keep(value : String) : Nil
    @@sink &+= value.bytesize.to_u64!
  end

  def self.keep(value : Bytes) : Nil
    @@sink &+= value.size.to_u64!
  end

  # Returns *line* repeated until it holds at least *size* bytes.
  def self.repeat(line : String, size : Int32 = SIZE) : Bytes
    String.build(size + line.bytesize) do |io|
      while io.bytesize < size
        io << line
      end
    end.to_slice
  end

  # Returns full-screen redraws as a curses program sends them: every row
  # addressed, styled and erased, *size* bytes in all.
  def self.redraw(cols : Int32, rows : Int32, size : Int32 = SIZE) : Bytes
    frame = String.build do |io|
      io << "\e[?2026h\e[H"
      rows.times do |y|
        io << "\e[" << y + 1 << ";1H"
        y.even? ? (io << "\e[7m") : (io << "\e[38;5;" << (y % 216 + 16) << 'm')
        x = 0
        while x < cols - 8
          io << "cell" << (x % 10) << ' ' << "\e[" << (x % 7 + 31) << 'm'
          x += 6
        end
        io << "\e[0m\e[K"
      end
      io << "\e[?2026l"
    end
    repeat(frame, size)
  end

  # Returns a terminal of *cols* x *rows* with *lines* lines of output in
  # its history.
  def self.filled(cols : Int32, rows : Int32, lines : Int32, history : Int32 = 10_000) : TermUtil::Terminal
    t = TermUtil::Terminal.new(cols, rows, TermUtil::Terminal::Options.new(history: history))
    data = String.build do |io|
      lines.times do |i|
        io << "line " << i << ": " << SAMPLES["SGR"]
        io << SAMPLES["ASCII"] if i % 3 == 0
      end
    end
    t.feed(data)
    t
  end

  # Feeds *data* to *t* in chunks of *chunk* bytes.
  def self.feed(t : TermUtil::Terminal, data : Bytes, chunk : Int32 = data.size) : Nil
    offset = 0
    while offset < data.size
      t.feed(data[offset, Math.min(chunk, data.size - offset)])
      offset += chunk
    end
    t.take_output
  end

  # Returns an RGBA image of *w* x *h* pixels with a gradient in it.
  def self.rgba(w : Int32, h : Int32) : Bytes
    Bytes.new(w * h * 4) do |i|
      p = i // 4
      case i % 4
      when 0 then (p % w * 255 // w).to_u8
      when 1 then (p // w * 255 // h).to_u8
      when 2 then ((p * 7) & 0xff).to_u8
      else        255_u8
      end
    end
  end

  # Returns the kitty graphics escape codes that transmit *payload* as
  # image 1, in chunks of 4096 base64 bytes.
  def self.kitty(control : String, payload : Bytes) : String
    data = Base64.strict_encode(payload)
    String.build do |io|
      offset = 0
      first = true
      loop do
        part = data[offset, 4096]
        offset += part.bytesize
        more = offset < data.bytesize
        io << "\e_G"
        io << control << ',' if first
        io << "m=" << (more ? 1 : 0) << ';' << part << "\e\\"
        first = false
        break unless more
      end
    end
  end

  # Returns a sixel image of *w* x *h* pixels in *colors* colors, in
  # vertical stripes.
  def self.sixel(w : Int32, h : Int32, colors : Int32 = 16) : String
    String.build do |io|
      io << "\eP0;1;0q\"1;1;" << w << ';' << h
      colors.times do |c|
        io << '#' << c << ";2;" << c * 100 // colors << ';' << 50 << ';' << 100 - c * 100 // colors
      end
      ((h + 5) // 6).times do |band|
        colors.times do |c|
          io << '#' << c
          x = 0
          while x < w
            stripe = Math.max(w // colors, 1)
            run = Math.min(stripe, w - x)
            io << '!' << run << (x // stripe % colors == c ? '~' : '?')
            x += run
          end
          io << '$'
        end
        io << '-'
      end
      io << "\e\\"
    end
  end
end
