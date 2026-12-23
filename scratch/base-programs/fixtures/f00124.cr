annotation Foo
end

@[Foo(x: 1)]
@[Foo(x: 2)]
module Moo
end

{% if Moo.annotations(Foo)[0][:x] == 1 && Moo.annotations(Foo)[1][:x] == 2 %}
  1
{% else %}
  'a'
{% end %}
