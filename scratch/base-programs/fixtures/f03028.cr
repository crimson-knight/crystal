require "prelude"

class Foo
  @ary = [1, 2, 3]

  def sum
    @ary.sum
  end
end

Foo.new.sum
