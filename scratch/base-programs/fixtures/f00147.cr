annotation Foo
end

@[Foo]
enum Moo
  A = 1
end

{% if Moo.annotation(Foo) %}
  1
{% else %}
  'a'
{% end %}
