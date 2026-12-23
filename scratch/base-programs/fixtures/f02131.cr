module Bar
end

struct Foo(T)
  include Bar
  def initialize(@base : Bar?)
  end
end
