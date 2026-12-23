annotation Foo
end

@[Foo(1, "foo", true, foo: "bar", "cat": 0..0)]
  module Moo
end

{% if Moo.annotation(Foo).args == {1, "foo", true} && Moo.annotation(Foo).named_args == {foo: "bar", cat: 0..0} %}
  1
{% else %}
  'a'
{% end %}
