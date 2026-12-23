macro foo(x)
  {% if x.is_a?(TypeNode) && x.name == "String" %}
    1
  {% else %}
    'a'
  {% end %}
end

foo(x: {{ String }})
