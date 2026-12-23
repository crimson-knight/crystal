class Foo
  @x = 1

  def x
    @x
  end
end

class Bar < Foo
end

Bar.new.x
