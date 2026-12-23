class Foo
  @block : -> Nil

  def initialize(@block)
  end

  def call
    @block.call
  end
end

a = 1
block = ->{ a = 2 }

Foo.new(block).call

a
