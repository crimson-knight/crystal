require "prelude"

class Server
  getter calls = 0_u8

  def build_listener : UInt8
    17_u8
  end

  def register(&handler : -> UInt8) : UInt8
    @calls += 1_u8
    handler.call
  end

  def start : UInt8
    listener = build_listener
    register { listener }
  end

  def start_directly : UInt8
    listener = build_listener
    listener
  end
end

class StoppedServer < Server
  def build_listener : UInt8
    raise "stopped"
  end
end

running = Server.new
stopped = StoppedServer.new
direct = begin
  stopped.start_directly
rescue ex
  ex.message
end
captured = begin
  stopped.start
rescue ex
  ex.message
end
direct == "stopped" && captured == "stopped" && stopped.calls == 0_u8 &&
  running.start == 17_u8 && running.calls == 1_u8
