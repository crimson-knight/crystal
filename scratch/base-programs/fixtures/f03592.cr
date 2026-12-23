require "prelude"

class Global
  @@x = [] of String
  @@runnables = [] of Runnable.class

  def self.x=(@@x)
  end

  def self.x
    @@x
  end

  def self.runnables
    @@runnables
  end
end

def run
  Global.runnables.each &.run
end

class Runnable
end

class Runnable
  macro inherited
    Global.runnables << self
  end

  def self.run : Nil
    Global.x << {{@type.name.stringify}}
    nil
  end
end

class Test < Runnable
end

run
Global.x.clear

class RunnableTest < Test
end

run
Global.x.join(", ")
