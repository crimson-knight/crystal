annotation Foo; end
annotation Bar; end

@[Foo(1)]
@[Bar(2)]
class Parent(T)
end

class Child < Parent(Int32)
end

{% if Child.superclass.annotations.map(&.[0]) == [1, 2] %}
  1
{% else %}
  'a'
{% end %}
