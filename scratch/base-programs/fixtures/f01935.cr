class Foo
  def initialize
    ->{ @foo = 1 }
  end

  def foo
    @foo
  end
end

Foo.new.foo
