class Foo
  @foo : self

  def initialize
    @foo = uninitialized self
  end

  def foo
    @foo
  end
end

Foo.new.foo
