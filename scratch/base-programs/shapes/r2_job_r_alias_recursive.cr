macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

alias Rec = Array(Rec) | Int32
class Foo
  def self.mark(n)
    n + 100
  end
end
def go(x : Rec)
  Foo.mark(1)
end
p go(1)
