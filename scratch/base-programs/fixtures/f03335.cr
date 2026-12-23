require "prelude"

class Global
  @@a = 0
  @@b = 0

  def self.a=(@@a)
  end

  def self.a
    @@a
  end

  def self.b=(@@b)
  end

  def self.b
    @@b
  end
end

def bar
  begin
    yield
  ensure
    Global.a = 1
  end
end

bar do
  while true
    break
  end
  Global.b = Global.a
end

Global.b
