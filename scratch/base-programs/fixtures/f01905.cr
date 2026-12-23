class Foo(T)
  def initialize(x : Int32)
  end
end

class Bar < Foo(Int32)
end

Bar.new
