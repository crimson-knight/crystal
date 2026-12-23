abstract struct Foo
  def initialize
    @x = 21
  end
end

struct Bar < Foo
  def initialize
    @x = 42
  end
end

struct Baz < Foo
end

Bar.new.as(Foo).@x
