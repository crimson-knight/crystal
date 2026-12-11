require "./wasm_boundary"

class ProbeError < Exception
  getter code : Int32

  def initialize(@code : Int32)
    super("probe error #{code}")
  end
end

def raise_probe_error(code : Int32) : Nil
  raise ProbeError.new(code)
end

WasmBoundary.observe("exceptions.raise_rescue") do
  begin
    raise_probe_error(7)
    {"no", "nothing was raised"}
  rescue error : ProbeError
    error.code == 7 ? {"works", "raise and rescue by class, with the exception's own fields"} : {"no", "code #{error.code}"}
  end
end

WasmBoundary.observe("exceptions.ensure") do
  list_of_steps = [] of String
  begin
    begin
      raise RuntimeError.new("inner")
    ensure
      list_of_steps << "ensure"
    end
  rescue RuntimeError
    list_of_steps << "rescue"
  end
  list_of_steps == ["ensure", "rescue"] ? {"works", "ensure runs before the outer rescue"} : {"no", list_of_steps.inspect}
end

WasmBoundary.observe("exceptions.overflow") do
  big = Int32::MAX
  begin
    big += 1
    {"no", "Int32::MAX + 1 gave #{big}"}
  rescue OverflowError
    {"works", "Int32::MAX + 1 raises OverflowError"}
  end
end

WasmBoundary.observe("exceptions.index_and_nil") do
  list_of_numbers = [1, 2, 3]
  index_error = begin
    list_of_numbers[10]
    false
  rescue IndexError
    true
  end
  table = {} of String => Int32
  key_error = begin
    table["missing"]
    false
  rescue KeyError
    true
  end
  index_error && key_error ? {"works", "IndexError and KeyError are raised and rescued"} : {"no", "index #{index_error}, key #{key_error}"}
end

WasmBoundary.observe("exceptions.in_fiber") do
  done = Channel(String).new
  spawn do
    begin
      raise_probe_error(3)
    rescue error : ProbeError
      done.send("rescued #{error.code}")
    end
  end
  message = done.receive
  message == "rescued 3" ? {"works", "raise and rescue inside a spawned fiber"} : {"no", message}
end

WasmBoundary.observe("exceptions.backtrace") do
  list_of_frames = begin
    raise_probe_error(1)
    [] of String
  rescue error : ProbeError
    error.backtrace? || [] of String
  end
  if list_of_frames.any?(&.includes?("raise_probe_error"))
    {"works", "Exception#backtrace names the raising method (#{list_of_frames.size} frames)"}
  elsif list_of_frames.empty?
    {"no", "Exception#backtrace is empty"}
  else
    {"partly", "Exception#backtrace has #{list_of_frames.size} frames without method names, first: #{list_of_frames.first}"}
  end
end
