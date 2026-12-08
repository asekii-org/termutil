require "../bench_helper"

CLEAR = "\e[H\e[2J\e[3J"

{ {64, 64}, {512, 512} }.each do |(w, h)|
  rgba = Bench.rgba(w, h)
  png = TermUtil::PNG.encode(rgba, w, h)
  rgb = Bytes.new(w * h * 3) { |i| rgba[i // 3 * 4 + i % 3] }
  kitty_rgba = Bench.kitty("a=t,i=1,f=32,s=#{w},v=#{h}", rgba)
  kitty_rgb = Bench.kitty("a=t,i=1,f=24,s=#{w},v=#{h}", rgb)
  kitty_png = Bench.kitty("a=t,i=1,f=100", png)
  kitty_show = Bench.kitty("a=T,i=1,f=100", png)
  sixel = Bench.sixel(w, h)
  iterm = "\e]1337;File=inline=1;size=#{png.size}:#{Base64.strict_encode(png)}\a"
  t = TermUtil::Terminal.new(80, 24)

  Bench.group("images: #{w}x#{h} pixels, PNG #{png.size} bytes") do |job|
    job.report("PNG.encode") { Bench.keep(TermUtil::PNG.encode(rgba, w, h)) }
    job.report("PNG.decode") { Bench.keep(TermUtil::PNG.decode(png).nil?) }
    job.report("kitty RGBA") { t.feed(kitty_rgba); t.take_output }
    job.report("kitty RGB") { t.feed(kitty_rgb); t.take_output }
    job.report("kitty PNG") { t.feed(kitty_png); t.take_output }
    job.report("kitty PNG, placed") { t.feed(CLEAR); t.feed(kitty_show); t.take_output }
    job.report("sixel, 16 colors") { t.feed(CLEAR); t.feed(sixel); t.take_output }
    job.report("iTerm2 PNG") { t.feed(CLEAR); t.feed(iterm); t.take_output }
  end
end
