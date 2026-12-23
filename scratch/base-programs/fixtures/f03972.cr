class Foo
  def initialize(@proc : Proc(Bar, Nil))
  end
end

module Bar
end

class Baz
  include Bar
end

def test(bar : Bar)
  if bar.is_a? Baz
    test bar
  end
end

def test(baz : Baz)
end

Foo.new(->test(Bar))
