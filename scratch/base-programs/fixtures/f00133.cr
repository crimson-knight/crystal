annotation Foo
end

@[Foo(1)]
module Moo
end

@[Foo(2)]
module Moo
end

{% if Moo.annotations(Foo)[0][0] == 1 && Moo.annotations(Foo)[1][0] == 2 %}
  1
{% else %}
  'a'
{% end %}
