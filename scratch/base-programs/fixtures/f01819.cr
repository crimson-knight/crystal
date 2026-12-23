module Foo
  def foo
    1
  end
end

class Gen(T)
  extend Foo
end

Gen(Int32).foo
