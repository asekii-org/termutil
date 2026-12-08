require "../bench_helper"

{1_000, 10_000}.each do |lines|
  t = Bench.filled(80, 24, lines)
  vt = t.capture(:vt)
  Bench.group("capture: 80x24, #{lines} lines of history") do |job|
    job.report("text") { Bench.keep(t.capture(:text)) }
    job.report("html") { Bench.keep(t.capture(:html)) }
    job.report("vt") { Bench.keep(t.capture(:vt)) }
    job.report("vt, state and images") { Bench.keep(t.capture(:vt, state: true, images: true)) }
    job.report("text, screen only") { Bench.keep(t.capture(:text, history: false)) }
    job.report("replay vt into a new terminal") do
      fresh = TermUtil::Terminal.new(80, 24)
      fresh.feed(vt)
      Bench.keep(fresh.take_output)
    end
  end
end
