class Foo
  def initialize(&block : Int32 -> Float64)
    @block = block
  end

  def block
    @block
  end
end

a = 1
foo = Foo.new { |x| x.to_f! + a }
foo.block.call(1).to_i!
