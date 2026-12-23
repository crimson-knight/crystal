lib LibFoo
end

class Foo
  def initialize
    LibFoo.nope(out @foo)
  end
end

Foo.new
