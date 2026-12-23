abstract class Foo
  def initialize(x : Char)
  end
end

class Bar < Foo
  def initialize(a, b)
    super(a)
  end
end

Bar.new(1, 2)
