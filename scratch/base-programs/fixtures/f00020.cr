module Foo
  abstract def foo
end

class Bar
  include Foo

  def foo
  end
end
