class Foo(T)
end

def foo(&block: Int32 -> Foo(T)) forall T
  yield 1
  Foo(T).new
end

foo { Foo(Float64).new }
