class Foo
  def foo(other) : Bool
    {% @type %}
    false
  end
end

class Bar1 < Foo
  def bar1
    1
  end

  def foo(other : self)
    other.bar1
  end
end

class Bar2 < Foo
  def bar2
    ""
  end

  def foo(other : self)
    other.bar2
  end
end

Foo.new.as(Foo).foo(Bar1.new)
