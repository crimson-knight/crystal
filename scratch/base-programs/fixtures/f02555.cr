require "prelude"

class Foo
end

class Bar < Foo
  def foo
  end
end

class Baz < Bar
end

class Ban < Bar
end

a = [nil, Foo.new, Bar.new, Baz.new]
a.push(Baz.new || Ban.new)
