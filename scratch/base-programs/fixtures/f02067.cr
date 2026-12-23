class Foo
  def initialize
    @bar = 1
  end

  def bar
    @bar
  end
end

def foo(&block : Foo ->)
  block
end

f = foo { |f| f.bar }
Foo.new
f
