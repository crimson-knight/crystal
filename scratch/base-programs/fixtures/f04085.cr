require "prelude"

class Counter
  def initialize(@step : Int32)
  end

  def steps : Int32
    add = ->(number : Int32) { number &+ @step }
    add.call(1)
  end
end

module Registry
  def self.describe(value : T) : String forall T
    describer = ->(item : T) { "#{T}:#{item}" }
    describer.call(value)
  end
end

DOUBLER = ->(number : Int32) { number &* 2 }

puts Counter.new(2).steps, Registry.describe(7), Registry.describe("seven"), DOUBLER.call(21)
