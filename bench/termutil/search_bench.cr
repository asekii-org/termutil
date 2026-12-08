require "../bench_helper"

t = Bench.filled(80, 24, 10_000)
Bench.group("search: 80x24, 10000 lines of history") do |job|
  job.report("literal, nearest match") { Bench.keep(t.search("worker")) }
  job.report("literal, oldest line") { Bench.keep(t.search("line 0:")) }
  job.report("literal, no match") { Bench.keep(t.search("absent")) }
  job.report("regex, no match") { Bench.keep(t.search(/lat\w+=\d{5}/)) }
  job.report("search_next x100") do
    t.search("ready")
    100.times { Bench.keep(t.search_next) }
  end
end
