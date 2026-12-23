class Foo
  def initialize(@foo : Int32)
  end

  def foo
    @foo
  end
end

var = Foo.new(1)
proc = ->var.foo
var = Foo.new(2)
proc.call
