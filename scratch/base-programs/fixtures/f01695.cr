{% begin %}
  {% _, x, *_, y = [1, 'a', "", nil, true] %}
  { {{x}}, {{y}} }
{% end %}
