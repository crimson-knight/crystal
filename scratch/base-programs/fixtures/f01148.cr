class Foo
  def initialize(@a = 1)
  end
end

class Bar < Foo
  def initialize
    super
  end
  def initialize(@a)
  end
end

Bar.new
