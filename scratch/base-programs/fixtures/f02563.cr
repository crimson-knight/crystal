abstract class Foo
  def foo(other)
    1
  end
end

abstract class Bar < Foo
end

class Bar1 < Bar
end

class Bar2 < Bar
end

class Baz < Foo
end

def foo(other : Bar1)
  1
end

def foo(other : Bar2)
  2.5
end

def foo(other : Baz)
  'a'
end

f = Bar1.new || Bar2.new || Baz.new
foo(f)
