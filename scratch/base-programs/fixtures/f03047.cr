class Parent
  @foo = 123

  def foo
    @foo
  end
end

class Child < Parent
  @foo = 0
end

Child.new.foo
