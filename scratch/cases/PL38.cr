macro mark(name)
  @[Bounds(x: 1..2)]
  def marked(x : Int32)
  end
end
mark(1)

module Runs
  def go
    mark(1)
  end
end

class Foo
  include Runs

  def mark(name)
    name
  end
end
p Foo.new.go
