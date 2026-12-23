annotation Foo
end

@[Foo]
class Moo
end

{% if Moo.annotation(Foo) %}
  1
{% else %}
  'a'
{% end %}
