class Foo
  def do; yield; end
end
class Bar < Foo
end

def foo
  x = Foo.new
  x = Bar.new
  x.do { return 1 }
  0
end

foo
