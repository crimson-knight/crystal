def foo
  yield
end

module Foo
  class Bar; end

  @@x : Bar.class
  @@x = foo { Bar }

  def self.x
    @@x
  end
end

Foo.x
