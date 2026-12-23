require "prelude"

class Foo(T)
  @ary = [1, 2, 3]

  def sum
    @ary.sum
  end
end

Foo(Int32).new.sum
