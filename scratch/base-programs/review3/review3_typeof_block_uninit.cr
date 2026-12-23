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

configure do
  x = uninitialized typeof(mark(1))
  x = 7
  p x
end
