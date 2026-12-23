class Foo
  @foo = 42

  def super
    @foo
  end

end

Foo.new.super
