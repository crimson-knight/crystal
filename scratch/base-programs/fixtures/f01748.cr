module Foo
  def foo
    1
  end
end

class Bar
  extend Foo
end

Bar.foo
