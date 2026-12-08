require "../bench_helper"

data = Bench.repeat("y\r\n")
long = Bench.repeat(Bench::SAMPLES["SGR"])

Bench.group("scroll past the history: #{data.size} bytes of short lines, 80x24", data.size) do |job|
  {0, 1_000, 10_000, 100_000}.each do |history|
    t = TermUtil::Terminal.new(80, 24, TermUtil::Terminal::Options.new(history: history))
    job.report("history #{history}") { Bench.feed(t, data, 4096) }
  end
end

Bench.group("scroll past the history: #{long.size} bytes of styled lines, 80x24", long.size) do |job|
  {0, 1_000, 10_000, 100_000}.each do |history|
    t = TermUtil::Terminal.new(80, 24, TermUtil::Terminal::Options.new(history: history))
    job.report("history #{history}") { Bench.feed(t, long, 4096) }
  end
end

Bench.group("scroll regions: #{data.size} bytes, 80x24, margins 5-20") do |job|
  t = TermUtil::Terminal.new(80, 24)
  t.feed("\e[5;20r\e[20;1H")
  job.report("index in region") { Bench.feed(t, data, 4096) }
  job.report("reverse index in region") do
    t.feed("\e[5;1H")
    4096.times { t.feed("\eM") }
  end
end
