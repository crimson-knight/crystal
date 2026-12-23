class Foo(T)
end

def foo(x : Foo(T)) forall T
  1
end

def foo(x : Int)
  'a'
end

x = 1 || Foo(Int32).new
foo(x)
