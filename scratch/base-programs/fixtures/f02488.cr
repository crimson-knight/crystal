class Foo(T)
end

class Bar
  def initialize
    @x = uninitialized Foo
  end
end

Bar.new
