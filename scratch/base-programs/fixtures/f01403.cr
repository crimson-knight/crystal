struct Int32
  def self.zero
    0
  end
end

class Foo
  @x : Int32

  def initialize
    @x = typeof(@x).zero
  end
end

Foo.new
