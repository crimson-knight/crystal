struct Foo
  def initialize(@bar : Bar?)
  end
end

struct Bar
  def initialize(@foo : Foo?)
  end
end

Foo.new(Bar.new(nil))
Bar.new(Foo.new(nil))
