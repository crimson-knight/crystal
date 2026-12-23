macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

class Foo
  @x : Int32 = Foo.mark(1)
  def self.mark(n)
    n + 100
  end
  def x
    @x
  end
end
p Foo.new.x
