def foo
  yield
end

module Foo
  def self.bar
    1
  end

  @@x : Int32
  @@x = foo { bar }

  def self.x
    @@x
  end
end

Foo.x
