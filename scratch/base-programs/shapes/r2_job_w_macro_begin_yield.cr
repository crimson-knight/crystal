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
  {% begin %}
    with Foo.new yield
  {% end %}
end
def go
  configure { mark(1) }
end
p go
