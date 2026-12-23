private class Foo
  def foo
    {{@type.stringify}}
  end
end

Foo.new.foo
