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

a = Hello.value

class Hello
  @@value : Int32 = begin
    Foo.set
    1 &+ 2
  end

  def self.value
    @@value
  end
end

a &+ Foo.x
