class Foo
end

module Moo(T)
  def initialize
    @x = T.new
  end

  def x
    @x
  end
end

class Gen(T)
  include Moo(T)
end

Gen(Foo).new.x
