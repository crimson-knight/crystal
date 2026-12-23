class Foo
end

class Bar < Foo
end

def foo(x : {Foo})
  x
end

foo({Bar.new})
