class Foo
  def initialize(@foo : Int32)
  end

  def foo
    @foo
  end
end

def bar(&block : -> Int32)
  block
end

f = ->(x : Foo) {
  bar { x.foo }
}

foo = Foo.new(100)
block = f.call(foo)
block.call
