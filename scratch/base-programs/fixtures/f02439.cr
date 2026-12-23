class Foo
  def foo
    1
  end
end

class Bar < Foo
  def foo
    x = ->{ super }
    x.call
  end
end

Bar.new.foo
