annotation Foo; end
annotation Bar; end

@[Foo]
@[Bar]
enum Moo
  A = 1
end

{% if Moo.annotations.map(&.name.id) == [Foo.id, Bar.id] %}
  1
{% else %}
  'a'
{% end %}
