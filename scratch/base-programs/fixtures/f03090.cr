struct Counted
  def initialize(@x : Int32)
    @y = @x &+ 1
  end

  def y : Int32
    @y
  end
end

class Holder
  @@counted = Counted.new(1)

  def self.counted : Counted
    @@counted
  end
end

Holder.counted.y
