class Bar
  def bar
    yield
    self
  end
end

module Foo
  def self.foo(count = 5)
    Bar.new
  end
end

Foo.foo(count: 3).bar { }
