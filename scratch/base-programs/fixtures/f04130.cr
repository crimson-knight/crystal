require "prelude"

class Global
  @@x = 0

  def self.x=(@@x)
  end

  def self.x
    @@x
  end
end

class Base
  def self.foo
    Global.x += 1
  end
end

class One < Base
  def self.foo
    Global.x += 3
    super
  end
end

Base.foo
One.foo
