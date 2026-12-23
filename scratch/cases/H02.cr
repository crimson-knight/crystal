def read
  {% begin %}
    @[Bounds(x: 1..2)]
    y = {{ 1 }}
  {% end %}
end
