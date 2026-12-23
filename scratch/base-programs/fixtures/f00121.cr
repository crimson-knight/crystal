annotation Foo
end

module Moo
end

{% if Moo.annotations(Foo).size == 0 %}
  1
{% else %}
  'a'
{% end %}
