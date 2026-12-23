class Foo
  def foo(&block : Int32 -> self )
    yield 1
  end
end

f = Foo.new
f.foo { 1 }
