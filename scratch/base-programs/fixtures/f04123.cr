class Foo
  def initialize(@x : Int32)
  end

  def foo
    @x
  end
end

class Bar < Foo
  def foo
    ->{ super }
  end
end

f = Bar.new(1).foo
f.call
