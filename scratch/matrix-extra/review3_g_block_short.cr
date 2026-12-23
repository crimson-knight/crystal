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

def run2(&block : Foo -> Int32)
  block.call(Foo.new)
end
p run2(&.mark(1))
