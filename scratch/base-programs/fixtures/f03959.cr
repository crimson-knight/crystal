class Foo
  @block : -> Nil

  def initialize(@block)
  end

  def call
    @block.call
  end
end

a = 1
block1 = ->{ a = 2 }
block2 = ->{ a = 3; nil }

Foo.new(block2 || block1).call

a
