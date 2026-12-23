class Foo
  def foo; 1; end
end
class Bar < Foo; end
class Baz
  def foo; 2; end
end

x = Foo.new
x = Bar.new
x = Baz.new
x.foo
