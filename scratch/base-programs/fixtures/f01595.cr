class Foo
  def foo(x)
    1
  end
end

class Bar < Foo
  def foo(x : self)
    {{ @type }}
    "x"
  end
end

class Baz < Bar
end

class Baz2 < Bar
end

(Baz.new || Baz2.new).foo(Baz.new)
