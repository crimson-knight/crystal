{% begin %}
  {%
    data = [{1, 2}, {3, 4}]
    value = 0
    data.each do |(k, v)|
      value += k
      value += v
    end
  %}
  {{ value }}
{% end %}
