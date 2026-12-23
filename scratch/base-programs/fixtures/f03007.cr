struct Nil
  def to_i!
    0
  end
end

class Bar
  def initialize
  end

  def initialize(@x : Int32?)
  end

  def x
    @x
  end
end

bar = Bar.new
bar.x.to_i!
