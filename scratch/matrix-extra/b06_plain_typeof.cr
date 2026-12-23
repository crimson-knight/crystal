macro mark(x)
  @[Bounds(x: 1..2)]
  y = 1
end
def run(&)
  yield
end
run { typeof(mark(1)) }
