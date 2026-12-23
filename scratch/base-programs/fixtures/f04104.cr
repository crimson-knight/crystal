struct Foo
  def initialize
    @value = 123
  end

  def value
    @value
  end
end

def foo
  _ = Foo.new
end

foo.value
