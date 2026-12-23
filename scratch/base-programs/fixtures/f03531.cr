# Comment line one.
# Comment line two.
# Comment line three.
class Model
  def initialize(@base : Int32)
  end

  def total : Int32
    sum = @base
    [1, 2, 3].each do |step|
      sum &+= step
    end
    adder = ->(value : Int32) { value &+ @base }
    adder.call(sum)
  end

  define_reader answer, 42

  def narrow(value : Int32 | String) : Int32
    value.as(Int32)
  end

  def boom : Int32
    raise "boom in the model" if @base > 100
    @base
  end
end
