class Foo
  def initialize(*@foo : *{Int32})
  end

  def foo
    @foo
  end
end

Foo.new(1).foo
