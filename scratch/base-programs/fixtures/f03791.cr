class Foo
  def initialize(@x : Int32)
  end
end

class Bar < Foo
end

class Baz < Bar
end

class Qux < Baz
  def initialize
    super(42)
  end

  def x
    @x
  end
end

Qux.new.x
