class Foo
  def foo
    {{ @type }}
  end
end

class Bar < Foo
end

(Foo.new || Bar.new).foo

def x
  {{ Bar.overrides?(Foo, "foo") }}
end

x
