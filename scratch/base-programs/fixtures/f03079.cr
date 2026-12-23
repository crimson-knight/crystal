require "prelude"

z = Foo.foo

class Foo
  @@foo : Int32
  @@foo = begin
    a = 10
    a
  end

  def self.foo
    pointerof(@@foo).value
  end
end

z
