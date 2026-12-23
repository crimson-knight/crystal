class Parent
  @foo = true

  def foo
    @foo
  end
end

class Child < Parent
  @foo = false
end

Child.new.foo ? 10 : 20
