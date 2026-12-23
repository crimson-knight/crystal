annotation Foo
end

@[Foo(1)]
module Moo
end

@[Foo(2)]
module Moo
end

{% if Moo.annotation(Foo)[0] == 2 %}
  1
{% else %}
  'a'
{% end %}
