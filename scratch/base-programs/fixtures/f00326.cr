class Foo(T)
  def foo(&block : -> T)
  end
end

Foo(String).new.foo { 1 }
