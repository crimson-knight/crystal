class Base
  def foo : Int32
    1
  end
end

class Sub1 < Base
  def foo : Char
    'a'
  end
end

class Sub2 < Base
  def foo
    1 + 2
  end
end

class Foo
  def initialize(base : Base)
    @x = base.foo
  end
end

Foo.new(Base.new).@x
