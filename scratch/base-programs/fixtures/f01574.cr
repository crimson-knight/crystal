class Foo
  def foo : Int32
    {{ @type }}
    {% begin %}
      bar_{{ "baz".id }}
    {% end %}
  end
end

class Bar < Foo
  def bar_baz
    1
  end
end

Bar.new.foo
