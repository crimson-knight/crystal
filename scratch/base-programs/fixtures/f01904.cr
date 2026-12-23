class Foo(T)
  def initialize(x : Int32)
  end

  def self.new(x : Char)
    new(1)
  end
end

class Bar < Foo(Int32)
end

Bar.new('a')
