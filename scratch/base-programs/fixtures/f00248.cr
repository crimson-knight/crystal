class Foo
  def foo(&block : self -> )
    yield 1
  end
end

f = Foo.new
f.foo {}
