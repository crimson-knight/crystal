class Global
  @@x = 0

  def self.x=(@@x)
  end

  def self.x
    @@x
  end
end

abstract class Foo
end

class Bar(T) < Foo
  def initialize
      Global.x &+= 1
      super
  end
end

class Baz(T) < Bar(T)
end

Baz(Int8).new

Global.x
