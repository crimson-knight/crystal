macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

class Foo
  def self.mark(name)
    name + 100
  end
end
def configure(&)
  with Foo yield
end
def go
  configure { mark(1) }
end
p go
