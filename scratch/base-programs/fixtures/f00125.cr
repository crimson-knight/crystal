annotation Foo
end

@[Foo]
@[Foo]
@[Foo]
class Moo
end

{% if Moo.annotations(Foo).size == 3 %}
  1
{% else %}
  'a'
{% end %}
