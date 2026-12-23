require "prelude"

class Foo
  BAR = 42

  @z : Int32

  def initialize
    @z = pointerof(BAR).value
  end

  def z
    @z
  end
end

Foo.new.z
