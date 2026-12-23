class Foo(T)
end

def foo(&block: Foo(Int32) -> )
  yield Foo(Int32).new
end

foo do |x|
  10.5
end
