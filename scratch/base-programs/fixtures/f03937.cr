class Foo
  def x
    1
  end
end

class Bar < Foo
  def x
    2
  end
end

def func(&block : Foo -> U) forall U
  block
end

f = func { |foo| foo.x }
f.call Bar.new
