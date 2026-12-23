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
  p typeof(mark(1))
end
