class Foo(T)
end

def foo(&block : -> Foo(T)) forall T
  block
  T
end

foo { Foo(Int32).new }
