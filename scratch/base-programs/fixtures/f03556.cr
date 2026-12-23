struct Nil
  def to_i!
    0
  end
end

class Foo
  @name : Int32?

  def foo : Int32
    {{ @type }}
    name = 1
    @name = name
  end
end

Foo.new.foo.to_i!
