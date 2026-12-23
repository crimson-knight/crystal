class Foo(T)
  def initialize
    @array = {} of T => Float64
  end

  def array
    @array
  end
end

Foo(Int32).new.array
