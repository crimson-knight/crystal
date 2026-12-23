lib LibC
  fun exit : NoReturn
end

class Foo
  @x : -> Int32

  def initialize
    @x = ->{ LibC.exit }
  end

  def x
    @x
  end
end

Foo.new.x
