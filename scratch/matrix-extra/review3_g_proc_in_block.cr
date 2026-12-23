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

def go
  configure { ->{ 5 }.call + mark(1) }
end
p go
