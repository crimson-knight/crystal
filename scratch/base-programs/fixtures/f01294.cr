require "prelude"

class Foo(T)
  def initialize
    @hash = {0 => :foo}
  end

  def hash
    @hash
  end
end

Foo(Float64).new.hash
