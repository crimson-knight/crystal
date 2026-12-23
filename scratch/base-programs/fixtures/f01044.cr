abstract class Packet(T)
end

abstract class OutgoingPacket(T) < Packet(T)
end

class Client
end

class Connection(T)
  def initialize
    @packets = Array(OutgoingPacket(T)).new
  end

  def packets
    @packets
  end
end

Connection(Client).new.packets
