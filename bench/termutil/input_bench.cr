require "../bench_helper"

KEYS = {
  TermUtil::KeyEvent.new(code: 'a'.ord.to_u32, text: "a"),
  TermUtil::KeyEvent.new(code: 'c'.ord.to_u32, mods: TermUtil::Mods::Control),
  TermUtil::KeyEvent.new(key: TermUtil::Key::Up),
  TermUtil::KeyEvent.new(key: TermUtil::Key::PageDown, mods: TermUtil::Mods::Shift | TermUtil::Mods::Alt),
  TermUtil::KeyEvent.new(key: TermUtil::Key::Return),
}

legacy = TermUtil::Terminal.new(80, 24)
kitty = TermUtil::Terminal.new(80, 24)
kitty.feed("\e[>31u")
Bench.group("key: #{KEYS.size} events") do |job|
  job.report("legacy") do
    KEYS.each { |k| Bench.keep(legacy.key(k)) }
    Bench.keep(legacy.take_output)
  end
  job.report("kitty, all flags") do
    KEYS.each { |k| Bench.keep(kitty.key(k)) }
    Bench.keep(kitty.take_output)
  end
end

mouse = {
  "X10"   => "\e[?1000h",
  "SGR"   => "\e[?1003h\e[?1006h",
  "pixel" => "\e[?1003h\e[?1016h",
}
Bench.group("mouse: 100 motion reports") do |job|
  mouse.each do |name, setup|
    t = TermUtil::Terminal.new(80, 24)
    t.feed(setup)
    job.report(name) do
      100.times { |i| Bench.keep(t.mouse(:motion, 0, i % 80, i % 24, held: true)) }
      Bench.keep(t.take_output)
    end
  end
end

text = String.build { |io| 1000.times { |i| io << "pasted line " << i << '\n' } }
plain = TermUtil::Terminal.new(80, 24)
bracketed = TermUtil::Terminal.new(80, 24)
bracketed.feed("\e[?2004h")
Bench.group("paste: #{text.bytesize} bytes", text.bytesize) do |job|
  job.report("plain") { plain.paste(text); Bench.keep(plain.take_output) }
  job.report("bracketed") { bracketed.paste(text); Bench.keep(bracketed.take_output) }
end
