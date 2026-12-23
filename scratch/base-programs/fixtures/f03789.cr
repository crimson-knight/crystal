class Global
  @@x = 0

  def self.x=(@@x)
  end

  def self.x
    @@x
  end
end

class Foo
  def initialize(@foo : Int32)
  end

  def self.new(foo : Int32) : self
    Global.x = foo &+ 1
    previous_def
  end
end

Foo.new(5)

Global.x
