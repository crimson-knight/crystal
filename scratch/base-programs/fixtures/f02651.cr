  class Foo
    def initialize(*, a, @[Deprecated] **opts)
    end
  end

  Foo.new(a: 1, bad: 2)
