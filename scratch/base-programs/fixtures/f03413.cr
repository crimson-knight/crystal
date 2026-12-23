require "prelude"

CONST = 1_i128 + 2_i128
class Foo(T)
  def initialize()
  end

  def t_incr
    T + 1
  end
end

class Bar < Foo(CONST)
end

Bar.new.t_incr
