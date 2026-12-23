abstract class Foo
end

abstract class Bar < Foo
end

class Bar2 < Bar
  def foo
    1
  end
end

class Bar3 < Foo
  def foo
    2.5
  end
end

class Baz < Foo
  def foo
    'a'
  end
end

f = Bar2.new || Bar3.new || Baz.new
x = f.foo
