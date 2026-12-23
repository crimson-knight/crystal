{% begin %}
  {% x = nil %}
  {% [{1, true, 'a', ""}].each { |(_, y, _, _)| x = y } %}
  {{ x }}
{% end %}
