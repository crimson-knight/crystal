require "prelude"

class Foo
  @@x = 0

  def self.set
    @@x = 3
  end

  def self.x
    @@x
  end
end

a = HELLO

HELLO = begin
  Foo.set
  1 &+ 2
end

a &+ Foo.x
