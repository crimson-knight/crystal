struct Bar(T)
  def initialize(@x : T)
  end
end

alias Foo = Int32 | Bar(Foo)
