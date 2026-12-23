macro foo(x)
  {% if x.is_a?(NumberLiteral) && x == 1 %}
    1
  {% else %}
    'a'
  {% end %}
end

CONST = 1
foo(x: {{ CONST }})
