class Foo
  @block : -> Nil

  def initialize
    @block = ->{ 1 }
  end

  def block
    @block
  end
end

Foo.new.block
