class Foo
  def foo
    1
  end
end

class Bar < Foo
end

class Generic(T)
  def initialize
    @value = uninitialized T
  end

  def value=(@value)
  end

  def value
    @value
  end
end

generic = Generic(Foo).new
generic.value = Foo.new
generic.value.foo
