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

def configure(&)
  with Foo.new yield
end

class Bar < Foo
  def go
    configure { mark(1) } + mark(2)
  end
end
p Bar.new.go
