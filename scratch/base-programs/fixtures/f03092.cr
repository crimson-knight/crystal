require "prelude"

module Loud
  def initialize
    @ran = true
    @x = 42
  end
end

struct S
  include Loud
  @x : Int32 = 1
  @ran : Bool = false

  def x : Int32
    @x
  end

  def ran? : Bool
    @ran
  end
end

class Holder
  @@v = S.new

  def self.v : S
    @@v
  end
end

"#{Holder.v.ran? ? "ran" : "skipped"} #{Holder.v.x}"
