class Foo
  def each
    yield self
  end

  def foo
    1
  end
end

class Bar < Foo
  def foo
    2
  end
end

a = Foo.new
a = Bar.new

y = 0
a.each {|x| y = x.foo}
y
