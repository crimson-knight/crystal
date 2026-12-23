class Foo
  def foo
    1
  end
end

class Bar < Foo
  def foo
    'a'
  end
end

bar = Bar.new
bar.as(Foo).foo
