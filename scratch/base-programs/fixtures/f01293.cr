require "prelude"

class Foo(T)
  def initialize
    @array = [0]
  end

  def array
    @array
  end
end

Foo(Float64).new.array
