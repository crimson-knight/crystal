class Foo
  def initialize(@x : Int32)
  end
end

class Bar < Foo
  def initialize(x)
    super
  end
end

Bar.new(1 || nil)
