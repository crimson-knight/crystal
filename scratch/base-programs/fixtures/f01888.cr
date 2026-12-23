class Foo
end

class Bar < Foo
end

def foo(x : {foo: Foo})
  x
end

foo({foo: Bar.new})
