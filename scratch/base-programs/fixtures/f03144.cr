struct Foo
  def initialize(@x : Int32)
  end

  def foo
    ->{ @x }
  end
end

Foo.new(1).foo.call
