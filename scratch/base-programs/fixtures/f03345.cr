require "prelude"

class Global
  @@x = 0

  def self.x=(@@x)
  end

  def self.x
    @@x
  end
end

def foo
  yield
ensure
  Global.x = 123
end

foo do
  break
end

Global.x
