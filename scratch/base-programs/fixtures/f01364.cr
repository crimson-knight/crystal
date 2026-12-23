class Foo
  @a : Int32

  def initialize
    @a = 5
  end

  def initialize(b)
    initialize
  end

  def a
    @a
  end
end

class Bar < Foo
end

Bar.new.a
