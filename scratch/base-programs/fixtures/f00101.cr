class Foo(T)
  def initialize(@foo : T)
  end
end

alias Bar = Foo(Bar | Int32)

Foo(Bar).new(Foo.new(1).as(Bar))
