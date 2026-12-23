class Foo(R)
  @x : Int32

  def initialize(@x = bar, &@block : -> R)
  end

  def bar
    10
  end

  def r
    @block.call
  end
end

Foo(Int32).new { 1 }.r
