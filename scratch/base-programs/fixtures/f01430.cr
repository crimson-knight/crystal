class Gen(T)
  def self.new(&block : -> T) : self
  end
end

class Foo
  def initialize
    @x = Gen.new { 1 }
  end
end

Foo.new
