class Foo
end

class Bar < Foo
end

class Capture(T)
  def initialize(@block : Foo -> T)
  end

  def block
    @block
  end
end

def capture(&block : Foo -> T) forall T
  Capture.new(block)
end

capture do |foo|
  Foo.new
end.block
