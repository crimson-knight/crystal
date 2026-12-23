class Foo
  def self.foo
    1
  end
end

class Bar < Foo
  def self.foo
    2
  end
end

class Baz < Bar
  def self.foo
    3
  end
end

class Gen(T)
  def initialize(x : T)
  end
end

ptr = Pointer(Foo.class).malloc(1_u64)
ptr.value = Bar || Baz
ptr.value.foo
