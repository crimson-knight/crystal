macro mark(name = Deprecated)
  @[{{ name }}]
  y = 1
end

module Runs
  def go
    {1, 2}.map { mark(1) }
    1
  end
end

class Foo
  extend Runs

  def self.mark(name = 1)
    name
  end
end

p(Foo.go)
