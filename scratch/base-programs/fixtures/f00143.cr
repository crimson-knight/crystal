annotation Foo
end

@[Foo(1)]
module Moo
end

{% if Moo.annotation(Foo)[0] == 1 %}
  1
{% else %}
  'a'
{% end %}
