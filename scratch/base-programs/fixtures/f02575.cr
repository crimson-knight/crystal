class Foo
end

class Bar < Foo
  @foo : Foo

  def initialize
    @foo = Foo.new
  end

  def foo
    @foo
  end
end

Bar.new.foo
