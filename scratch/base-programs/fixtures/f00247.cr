class Foo
  def foo(&block : self -> )
    yield self
  end
end

f = Foo.new
a = nil
f.foo do |x|
  a = x
end
a
