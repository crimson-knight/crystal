annotation Foo; end

module Moo
end

{% if Moo.annotations.empty? %}
  1
{% else %}
  'a'
{% end %}
