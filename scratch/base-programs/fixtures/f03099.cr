require "prelude"

class Foo
  @@x : Int32?
  @@x = 1

  def self.x
    pointerof(@@x).value
  end
end

class Bar
  def self.bar
    Foo.x
  end
end

Bar.bar
