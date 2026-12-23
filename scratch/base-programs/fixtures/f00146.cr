annotation Foo
end

@[Foo]
struct Moo
end

{% if Moo.annotation(Foo) %}
  1
{% else %}
  'a'
{% end %}
