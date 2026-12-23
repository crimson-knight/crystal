{% begin %}
  {% a = nil %}
  {% a ||= 1 %}
  {% if a %}
    1
  {% else %}
    'a'
  {% end %}
{% end %}
