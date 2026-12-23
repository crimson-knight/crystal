class Foo
  def foo
    1
  end
end

class Bar < Foo
  def foo
    1.5
  end
end

bar = Bar.new
x = bar.as(Foo).foo
x.to_i!
