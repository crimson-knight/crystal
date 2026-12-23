module Bar
  def bar
    123
  end
end

module Foo
  include Bar

  def bar
    super
  end
end

class Base
  include Foo
end

class Child < Base
end

(Base.new || Child.new).bar
