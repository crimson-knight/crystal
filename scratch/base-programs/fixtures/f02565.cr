abstract class Foo
end

abstract class Bar < Foo
end

class Bar1 < Bar
  def foo(x : Bar1); end
  def foo(x : Bar2); end
  def foo(x : Baz); end
end

class Bar2 < Bar
  def foo(x : Bar1); end
  def foo(x : Bar2); end
  def foo(x : Baz); end
end

class Baz < Foo
  def foo(x : Bar1); end
  def foo(x : Bar2); end
  def foo(x : Baz); end
end

f = Bar1.new || Bar2.new || Baz.new
f.foo(f)
