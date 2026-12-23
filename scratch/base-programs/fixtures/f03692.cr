struct Nil
  def to_i!
    0
  end
end

class Foo
  @x : Int32?

  macro method_missing(call)
    @x = {{call.args[0]}}
    @x
  end
end

foo = Foo.new
foo.bar(1).to_i!
