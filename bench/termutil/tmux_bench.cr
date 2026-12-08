require "../bench_helper"

output = String.build do |io|
  Bench::SAMPLES.each_value do |line|
    io << "%output %1 "
    line.each_byte { |b| b < 0x20 || b == 0x5c ? (io << '\\' << b.to_s(8).rjust(3, '0')) : io.write_byte(b) }
    io << '\n'
  end
end
reply = "%begin 1 2 1\n" + ("window line with some text\n" * 50) + "%end 1 2 1\n"
layout = "%layout-change @1 b25d,80x24,0,0{40x24,0,0,1,39x24,41,0,2} b25d,80x24,0,0{40x24,0,0,1,39x24,41,0,2} *\n"

{"%output" => output, "replies" => reply, "%layout-change" => layout}.each do |name, line|
  data = Bench.repeat(line)
  Bench.group("tmux control mode #{name}: #{data.size} bytes", data.size) do |job|
    job.report("Control#feed") do
      control = TermUtil::Tmux::Control.new
      control.feed(data) { |n| Bench.keep(n.hash) }
    end
  end
end
