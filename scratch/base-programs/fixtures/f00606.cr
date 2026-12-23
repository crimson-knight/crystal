class Foo
  def initialize(&block : Int32 -> Float64)
    @block = block
  end

  def block
    @block
  end
end

foo = Foo.new { |x| x.to_f }
foo.block
