macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

class Foo
  def mark(n)
    n + 100
  end
end
def configure(&)
  with Foo.new yield
end
LIMIT = configure { mark(1) }
p LIMIT
