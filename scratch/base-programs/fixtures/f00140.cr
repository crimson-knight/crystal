annotation Foo
end

module Moo
end

{% if Moo.annotation(Foo) %}
  1
{% else %}
  'a'
{% end %}
