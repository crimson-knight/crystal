annotation Foo
end

@[Foo(extra: "three", "foo": 99)]
  module Moo
end

{% if Moo.annotation(Foo).named_args == {extra: "three", foo: 99} %}
  1
{% else %}
  'a'
{% end %}
