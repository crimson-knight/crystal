macro mark(x)
  @[Bounds(x: 1..2)]
  y = {{x}}
end
[1].each { mark(1) }
