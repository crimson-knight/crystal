macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

class Foo
  def self.mark(n)
    n + 100
  end
end
def go(x : T) forall T
  T.mark(1)
end
p go(Foo.new)
