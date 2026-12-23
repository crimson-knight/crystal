module Bar(T)
end

struct Foo(T)
  include Bar(T)
  def initialize(@base : Bar(T)?)
  end
end
