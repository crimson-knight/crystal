abstract struct Base
end

struct Foo(T) < Base
  def initialize(@x : T)
  end
end

z = sizeof(Base)

Foo({Int32, Int32, Int32, Int32})

z
