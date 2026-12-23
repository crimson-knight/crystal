def capture(&block)
  block
end

class Foo
  def initialize
    capture { @foo = 1 }
  end

  def foo
    @foo
  end
end

Foo.new.foo
