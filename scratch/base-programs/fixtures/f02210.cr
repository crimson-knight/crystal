class Foo
end

class Bar < Foo
end

def foo(a : NamedTuple(x: Foo))
  1
end

def foo(a : NamedTuple(x: Bar))
  true
end

foo({x: Bar.new})
