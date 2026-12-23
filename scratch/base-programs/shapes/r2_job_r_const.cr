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
LIST = Foo.new
def go
  LIST.mark(1)
end
p go
