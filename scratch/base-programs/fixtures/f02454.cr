class Foo
  def initialize
  end
end

class Bar < Foo
  def initialize(x)
  end
end

class Baz < Bar
  def initialize
    super()
  end
end

Baz.new
