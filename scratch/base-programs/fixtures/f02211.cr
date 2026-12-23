class Foo
end

class Bar < Foo
end

def foo(a : NamedTuple(x: Bar))
  true
end

def foo(a : NamedTuple(x: Foo))
  1
end

foo({x: Bar.new})
