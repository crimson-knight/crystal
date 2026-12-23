class Foo
  def bar_baz
    1
  end

  def foo : Int32
    {{ @type }}
    {% begin %}
      bar_{{ "baz".id }}
    {% end %}
  end
end

Foo.new.foo
