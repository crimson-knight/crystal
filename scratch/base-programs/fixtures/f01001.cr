class Foo(T)
  def self.foo
    1
  end
end

class Bar < Foo(Int32)
end

Bar.foo
