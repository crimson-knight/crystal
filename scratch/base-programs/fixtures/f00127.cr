annotation Foo
end

@[Foo]
enum Moo
  A = 1
end

{% if Moo.annotations(Foo).size == 1 %}
  1
{% else %}
  'a'
{% end %}
