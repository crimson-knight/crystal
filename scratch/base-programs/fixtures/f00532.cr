class Gen(T)
  def self.t
    T
  end
end

class Foo
  class Bar < Gen(self)
  end
end

Foo::Bar.t
