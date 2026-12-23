class Foo
  def initialize(@x : Int32)
  end

  macro method_missing(call)
    @{{call.name.id}}
  end
end

def bar
  foo = Foo.new(10)
  with foo yield
end

bar do
  x
end
