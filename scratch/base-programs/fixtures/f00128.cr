annotation Foo
end

@[Foo]
@[Foo]
lib Moo
  A = 1
end

{% if Moo.annotations(Foo).size == 2 %}
  1
{% else %}
  'a'
{% end %}
