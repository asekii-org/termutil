require "../bench_helper"

{1_000, 10_000}.each do |lines|
  t = Bench.filled(80, 24, lines)
  Bench.group("resize: #{lines} lines of history") do |job|
    job.report("80 -> 120 -> 80 columns, reflow") do
      t.resize(120, 24)
      t.resize(80, 24)
    end
    job.report("24 -> 50 -> 24 rows") do
      t.resize(80, 50)
      t.resize(80, 24)
    end
  end

  plain_t = TermUtil::Terminal.new(80, 24, TermUtil::Terminal::Options.new(reflow: false))
  plain_t.feed(Bench.repeat(Bench::SAMPLES["SGR"], 200 * lines))
  Bench.group("resize without reflow: #{lines}+ lines of history") do |job|
    job.report("80 -> 120 -> 80 columns") do
      plain_t.resize(120, 24)
      plain_t.resize(80, 24)
    end
  end
end

t = Bench.filled(200, 60, 10_000)
Bench.group("read cells: 200x60, 10000 lines of history") do |job|
  job.report("row_text, screen") { 60.times { |y| Bench.keep(t.row_text(y)) } }
  job.report("cell, screen") do
    60.times { |y| 200.times { |x| Bench.keep(t.cell(x, y).hash) } }
  end
  job.report("text_range, 1000 rows") { Bench.keep(t.text_range({0, -1000}, {199, 0})) }
end
