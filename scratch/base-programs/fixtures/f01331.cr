class Foo
  def self.new : Int32
    1
  end
end

class Bar
  def initialize
    @x = Foo.new
  end

  def x
    @x
  end
end

Bar.new.x
