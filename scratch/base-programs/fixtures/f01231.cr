class Foo
end

class Bar < Foo
  def foo
    @x = 1.5
  end
end

class Foo
  def initialize
    @x = 1
  end

  def x
    @x
  end
end

Bar.new.foo
