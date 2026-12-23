  class Foo
    def initialize(x, *, a, @[Deprecated] b)
    end
  end

  Foo.new(0, a: 1, b: 2)
