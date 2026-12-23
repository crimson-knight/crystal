require "prelude"

class Foo
  def self.foo
    1
  end

  @@x = self.as(Foo.class)

  def self.x
    @@x
  end
end

Foo.x.foo
