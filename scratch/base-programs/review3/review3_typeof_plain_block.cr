macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

def run2(&)
  yield
end
def mark(name)
  1
end
run2 { p typeof(1) }
