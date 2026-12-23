class Object
  def foo
  end
end

abstract class Foo
end

class Bar1 < Foo
end

class Bar2 < Foo
end

f = Bar1.new || Bar2.new
f.foo
