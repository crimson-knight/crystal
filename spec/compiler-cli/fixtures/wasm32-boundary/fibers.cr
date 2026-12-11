require "./wasm_boundary"
require "wait_group"

WasmBoundary.observe("fibers.spawn_yield") do
  list_of_steps = [] of String
  spawn { list_of_steps << "fiber" }
  list_of_steps << "main"
  Fiber.yield
  list_of_steps == ["main", "fiber"] ? {"works", "spawn runs at the next Fiber.yield"} : {"no", list_of_steps.inspect}
end

WasmBoundary.observe("fibers.channel") do
  channel = Channel(Int32).new
  spawn { 3.times { |index| channel.send(index) } }
  list_of_received = Array.new(3) { channel.receive }
  buffered = Channel(Int32).new(2)
  buffered.send(7)
  buffered.send(8)
  if list_of_received == [0, 1, 2] && buffered.receive == 7
    {"works", "unbuffered and buffered channels"}
  else
    {"no", list_of_received.inspect}
  end
end

WasmBoundary.observe("fibers.sleep") do
  started_at = Time.instant
  done = Channel(Nil).new
  spawn do
    sleep 20.milliseconds
    done.send(nil)
  end
  done.receive
  elapsed = Time.instant - started_at
  if elapsed >= 20.milliseconds
    {"works", "sleep 20.milliseconds in a fiber"}
  else
    {"no", "sleep returned after #{elapsed.total_milliseconds} ms"}
  end
end

WasmBoundary.observe("fibers.select_timeout") do
  never = Channel(Int32).new
  chosen = select
  when value = never.receive
    "value #{value}"
  when timeout(10.milliseconds)
    "timeout"
  end
  chosen == "timeout" ? {"works", "select with timeout(10.milliseconds)"} : {"no", chosen}
end

WasmBoundary.observe("fibers.wait_group") do
  total = 0
  wait_group = WaitGroup.new(4)
  4.times do |index|
    spawn do
      total += index
      wait_group.done
    end
  end
  wait_group.wait
  total == 6 ? {"works", "WaitGroup across 4 fibers"} : {"no", "total #{total}"}
end

WasmBoundary.observe("fibers.mutex") do
  mutex = Mutex.new
  counter = 0
  done = Channel(Nil).new
  8.times do
    spawn do
      100.times do
        mutex.synchronize do
          value = counter
          Fiber.yield
          counter = value + 1
        end
      end
      done.send(nil)
    end
  end
  8.times { done.receive }
  counter == 800 ? {"works", "Mutex#synchronize across 8 fibers that yield inside it"} : {"no", "counter #{counter}"}
end
