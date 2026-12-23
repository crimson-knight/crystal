class Gen(T)
  def self.new(&block)
    Gen(T).build
  end

  def self.build : self
  end
end

class Foo
  def initialize
    @x = Gen.new { }
  end
end

Foo.new
