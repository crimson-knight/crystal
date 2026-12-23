def f(x)
end

class A
  def initialize
    @a = 0
    f(self)
    @a = 0
  end

  def a
    @a
  end
end

A.new.a
