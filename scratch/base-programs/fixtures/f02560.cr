abstract class Foo
end

class Bar1 < Foo
  def foo
    1
  end
end

class Bar2 < Foo
  def foo
    2.5
  end
end

f = Bar1.new || Bar2.new
x = f.foo
