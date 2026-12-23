macro mark(name = Deprecated)
  @[{{ name }}]
  y = 1
end

module Runs
  def go
    [1].each { mark }
    1
  end
end

class Foo
  include Runs

  def mark
    3
  end
end

p(Foo.new.go)
