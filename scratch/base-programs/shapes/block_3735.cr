macro mark(name = Deprecated)
  @[{{ name }}]
  y = 1
end

module Marks
  def mark
    3
  end
end

class Foo
  include Marks

  def go
    {1, 2}.map { mark }
    1
  end
end

p(Foo.new.go)
