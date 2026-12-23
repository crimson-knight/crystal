class Foo(T)
  def foo(&block : T -> )
    yield 1
  end
end

Foo(String).new.foo {}
