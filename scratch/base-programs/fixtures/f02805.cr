class Foo
  def foo
    yield value
  end
  def value
    1
  end
end

Foo.new.foo { |x| x &+ 1 }
