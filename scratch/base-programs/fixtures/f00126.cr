annotation Foo
end

@[Foo]
@[Foo]
@[Foo]
@[Foo]
struct Moo
end

{% if Moo.annotations(Foo).size == 4 %}
  1
{% else %}
  'a'
{% end %}
