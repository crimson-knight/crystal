class Foo
  def self.new
    allocate
  end

  def foo
    1
  end
end

class Bar < Foo
  def foo
    2
  end
end

foo = (Bar || Foo).new
foo.foo
