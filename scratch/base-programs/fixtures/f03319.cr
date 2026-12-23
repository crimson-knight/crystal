require "prelude"

class Ex1 < Exception
  def to_s(io)
    io << "Ex1"
  end
end

x = ""
begin
  raise Ex1.new
rescue ex
  x = ex.to_s
end

x
