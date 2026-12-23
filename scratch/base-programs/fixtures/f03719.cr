struct Int32
  def self.foo
    10
  end
end

module Foo(T)
  def self.foo
    T.foo
  end
end

Foo(Int32).foo
