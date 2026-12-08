require "../bench_helper"

random = Random.new(42)
inputs = {
  "terminal output" => Bench.filled(80, 24, 2_000).capture(:vt).to_slice[0, 64 * 1024],
  "zeros"           => Bytes.new(64 * 1024),
  "random"          => random.random_bytes(64 * 1024),
}

inputs.each do |name, input|
  table = TermUtil::LZ4::HashTable.new
  encoded = Bytes.new(TermUtil::LZ4.compress_bound(input.size))
  encoded = encoded[0, TermUtil::LZ4.compress(input, encoded, table)]
  decoded = Bytes.new(input.size)
  Bench.group("LZ4 #{name}: #{input.size} -> #{encoded.size} bytes", input.size) do |job|
    buffer = Bytes.new(TermUtil::LZ4.compress_bound(input.size))
    job.report("compress") { Bench.keep(TermUtil::LZ4.compress(input, buffer, table)) }
    job.report("decompress") { Bench.keep(TermUtil::LZ4.decompress(encoded, decoded)) }
  end
end
