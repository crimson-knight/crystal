class Foo
  def initialize
    @barbara = 1
  end
end

class Bar < Foo
  def foo
    @bazbaza.abs
  end
end

Bar.new.foo
