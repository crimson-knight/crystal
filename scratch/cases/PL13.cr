def read
  {% begin %}
    @[:: # use Bounds(x: 1..2) on the method
      Deprecated]
    y = 1
  {% end %}
end
p read
