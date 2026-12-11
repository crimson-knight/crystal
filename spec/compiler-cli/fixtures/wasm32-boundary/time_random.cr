require "./wasm_boundary"

WasmBoundary.observe("time.now_utc") do
  now = Time.utc
  now.year >= 2025 ? {"works", "Time.utc reads the host clock"} : {"no", "Time.utc is #{now}"}
end

WasmBoundary.observe("time.monotonic") do
  first = Time.instant
  sum = 0
  100_000.times { |index| sum &+= index }
  second = Time.instant
  second >= first ? {"works", "Time.instant never goes backward"} : {"no", "went backward"}
end

WasmBoundary.observe("time.format_parse") do
  time = Time.utc(2026, 12, 10, 8, 30, 0)
  text = time.to_rfc3339
  parsed = Time.parse_rfc3339(text)
  parsed == time && time.to_s("%Y-%m-%d") == "2026-12-10" ? {"works", "Time formatting and parsing"} : {"no", text}
end

WasmBoundary.observe("time.local_zone") do
  location = Time::Location.local
  location.name == "UTC" || location.name == "Local" ? {"partly", "Time::Location.local is #{location.name}: the host's zone is not passed in"} : {"works", location.name}
end

WasmBoundary.observe("time.named_zone") do
  location = Time::Location.load("America/New_York")
  {"works", "Time::Location.load(\"America/New_York\") gives #{location.name}"}
end

WasmBoundary.observe("time.fixed_offset") do
  location = Time::Location.fixed(-5 * 3600)
  time = Time.utc(2026, 1, 1, 12, 0, 0).in(location)
  time.hour == 7 ? {"works", "Time::Location.fixed offsets"} : {"no", "hour #{time.hour}"}
end

WasmBoundary.observe("random.secure") do
  bytes = Random::Secure.random_bytes(32)
  other = Random::Secure.random_bytes(32)
  bytes != other && bytes.any?(&.!=(0)) ? {"works", "Random::Secure reads the host's random_get"} : {"no", "repeated or zero bytes"}
end

WasmBoundary.observe("random.seeded") do
  first = Random.new(42).rand(1_000_000)
  second = Random.new(42).rand(1_000_000)
  first == second ? {"works", "Random.new(seed) is deterministic"} : {"no", "#{first} != #{second}"}
end

WasmBoundary.observe("random.default") do
  values = Array.new(10) { rand(1_000_000) }
  values.uniq.size > 1 ? {"works", "rand and Random::DEFAULT"} : {"no", "rand repeated #{values.first}"}
end
