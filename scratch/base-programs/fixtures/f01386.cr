class Parent; end
class Child < Parent; end

class Foo
  @x : Parent?

  def x
    @x
  end
end

Foo.new.x
