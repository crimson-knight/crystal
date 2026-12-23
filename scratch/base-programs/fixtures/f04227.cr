class Foo
  def self.foo
    1
  end
end

abstract class Bar < Foo
  def self.foo
    2
  end
end

class Baz < Foo
  def self.foo
    3
  end
end

(Bar || Foo || Baz).foo
