require "prelude"

class Foo
  @[ThreadLocal]
  @@x : Foo?
  @@x = nil

  def self.x
    @@x ||= new
  end

  def initialize
    Foo.x
  end
end

0
