class Foo
  def foo
    1
  end
end

class Bar < Foo
end

{{ Bar.overrides?(Foo, "foo") }}
