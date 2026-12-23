class Foo
  def initialize
    @x = uninitialized Int32[4]
  end

  def x
    @x
  end
end

Foo.new.x
nil
