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
  begin
    yield
  ensure
    Global.x += 1
  end
end

def bar
  begin
    foo do
      return
    end
  ensure
    Global.x += 1
  end
end

bar

Global.x
