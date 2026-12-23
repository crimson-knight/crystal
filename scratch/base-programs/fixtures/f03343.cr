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

def foo
  begin
    yield
    Global.b = Global.a
  ensure
    Global.a += 1
  end
end

begin
  foo do
    begin
      next
    ensure
      Global.a += 1
    end
  end
ensure
  Global.a += 1
end

Global.b
