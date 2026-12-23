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
  raise "foo"
rescue
  Global.x += 1
  return
ensure
  Global.x += 1
end

foo

Global.x
