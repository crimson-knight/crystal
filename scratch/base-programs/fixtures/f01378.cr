class Foo
  @baz = Baz.new

  def baz
    @baz
  end
end

class Bar < Foo
  def initialize
    @baz.x = 2
  end
end

class Baz
  def initialize
    @x = 1
  end

  def x=(@x)
  end

  def x
    @x
  end
end

Bar.new.baz.x
