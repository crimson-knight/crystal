require "prelude"

{% begin %}
  %a = "world"
  "hello #{ [{ %a, %a }, %a] }"
{% end %}
