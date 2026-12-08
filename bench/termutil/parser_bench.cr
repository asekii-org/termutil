require "../bench_helper"

Bench::SAMPLES.each do |name, line|
  data = Bench.repeat(line)
  t = TermUtil::Terminal.new(80, 24)
  Bench.group("feed #{name}: #{data.size} bytes, 80x24", data.size) do |job|
    Bench::CHUNKS.each do |chunk|
      job.report("#{chunk} B chunks") { Bench.feed(t, data, chunk) }
    end
  end
end

{ {80, 24}, {200, 60} }.each do |(cols, rows)|
  data = Bench.redraw(cols, rows)
  t = TermUtil::Terminal.new(cols, rows)
  Bench.group("feed full-screen redraws: #{data.size} bytes, #{cols}x#{rows}", data.size) do |job|
    Bench::CHUNKS.each do |chunk|
      job.report("#{chunk} B chunks") { Bench.feed(t, data, chunk) }
    end
  end
end
