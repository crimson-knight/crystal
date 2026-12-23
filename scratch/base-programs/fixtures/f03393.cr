class Bar(T)
  def x
    {% if T == FooBase(Int32) %} 1 {% else %} 2 {% end %}
  end
end

class FooBase(T)
  @bar = Bar(FooBase(T)).new

  def bar
    @bar
  end
end

class Foo(T) < FooBase(T)
end

Foo(Int32).new.bar.x
