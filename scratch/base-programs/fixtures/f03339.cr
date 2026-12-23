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
    begin
      raise "foo"
    rescue
      Global.x += 1
      return
    end
  ensure
    Global.x += 1
  end
end

foo

Global.x
