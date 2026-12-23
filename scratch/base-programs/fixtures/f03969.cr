class Foo
  def initialize(@foo : Int32)
  end

  def foo
    @foo
  end
end

class Test
  @ivar = Foo.new(1)

  def test
    proc = ->@ivar.foo
    @ivar = Foo.new(2)
    proc.call
  end
end

Test.new.test
