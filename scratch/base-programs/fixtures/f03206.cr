require "prelude"

Module.method

module Module
  def self.value
    1 &+ 2
  end

  @@x : Int32 = value

  def self.method
    @@x
  end
end
