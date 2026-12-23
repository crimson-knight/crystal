require "prelude"

class Foo
  @[ThreadLocal]
  @@a = 123

  def self.a
    @@a
  end
end

Foo.a
