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

class Page
  configure { p typeof(mark(1)) }
end
