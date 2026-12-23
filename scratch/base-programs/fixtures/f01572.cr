def bar_baz
  1
end

class Foo
  def foo : Int32
    {{ @type }}
    {% begin %}
      bar_{{ "baz".id }}
    {% end %}
  end
end

Foo.new.foo
