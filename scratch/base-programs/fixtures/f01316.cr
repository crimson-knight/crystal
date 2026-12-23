class Foo
  def initialize(@x)
  end
end

class Bar < Foo
  def initialize
  end
end

Bar.new
