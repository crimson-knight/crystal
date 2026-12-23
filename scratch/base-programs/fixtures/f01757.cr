module Foo
  class T
  end

  def foo
    T
  end
end

class Bar
  class T
  end

  include Foo
end

Bar.new.foo
