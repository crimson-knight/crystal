macro mark(name = Deprecated)
  @[{{ name }}]
  y = 1
end

module Marks
  def mark(name = 1)
    name
  end
end

class Foo
  include Marks

  def go
    1.times { mark 1 }
    1
  end
end

p(Foo.new.go)
