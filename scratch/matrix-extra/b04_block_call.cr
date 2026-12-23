macro mark(x)
  @[Bounds(x: 1..2)]
  y = {{x}}
end
def run(&)
  yield
end
run { mark(1) }
