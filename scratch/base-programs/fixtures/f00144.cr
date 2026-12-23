annotation Foo
end

@[Foo(x: 1)]
module Moo
end

{% if Moo.annotation(Foo)[:x] == 1 %}
  1
{% else %}
  'a'
{% end %}
