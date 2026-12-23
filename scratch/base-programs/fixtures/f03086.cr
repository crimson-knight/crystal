require "prelude"

struct State
  def initialize(@a : Int32)
  end

  def a : Int32
    @a
  end
end

IDENTITY = State.new(1)
