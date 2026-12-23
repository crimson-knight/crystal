class Foo
  def bar
    3
  end
end

def func(&block : -> Int32)
  block.call
end

CONST = begin
  foo = Foo.new
  func do
    foo.bar
  end
end

CONST
