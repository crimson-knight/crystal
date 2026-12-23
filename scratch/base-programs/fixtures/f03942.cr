class Ref
end

class Context
  def initialize
    @x = Ref.new
  end

  def run
    @x.object_id
  end

  def it(&block)
    block.call
  end
end

struct Foo
  def initialize
    @x = 0
    @y = 0
    @z = 42
    @w = 0
  end
end

context = Context.new
context.it do
  Foo.new
end
context.run
