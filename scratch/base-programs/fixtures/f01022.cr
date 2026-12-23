class Foo(T)
  def initialize(&block : T -> )
    block
  end
end

Foo.new { |x| }
