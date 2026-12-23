macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

class Foo
  def mark(name)
    name + 100
  end
end

macro run_with
  with Foo.new yield
end
def configure(&)
  run_with
end
def go
  configure { mark(1) }
end
p go
