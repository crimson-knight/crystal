annotation Foo
end

@[Foo]
@[Foo]
module Moo
end

{% if Moo.annotations(Foo).size == 2 %}
  1
{% else %}
  'a'
{% end %}
