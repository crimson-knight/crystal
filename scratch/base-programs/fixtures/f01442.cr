class Gen(T)
  def self.new(x : T)
    Gen(T).build
  end

  def self.build : self
    new
  end
end

class Foo < Gen(Int32)
  def initialize
    @x = Gen.new('a')
  end
end

Foo.new
