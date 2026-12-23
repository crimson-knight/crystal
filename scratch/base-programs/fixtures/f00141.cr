annotation Foo
end

annotation Bar
end

@[Bar]
module Moo
end

{% if Moo.annotation(Foo) %}
  1
{% else %}
  'a'
{% end %}
