annotation Foo
end

@[Foo(1, "foo", true)]
  module Moo
end

{% if Moo.annotation(Foo).args == {1, "foo", true} %}
  1
{% else %}
  'a'
{% end %}
