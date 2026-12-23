require "prelude"

abstract class Entry
  abstract def amount : Int32
end

class Credit < Entry
  def initialize(@amount : Int32)
  end

  def amount : Int32
    @amount
  end
end

class Debit < Entry
  def initialize(@amount : Int32)
  end

  def amount : Int32
    -@amount
  end
end

class Ledger
  PREFIX = "step"
  @@steps_taken = 0

  def self.steps_taken : Int32
    @@steps_taken
  end

  def initialize
    @list_of_entries = [] of Entry
    @notes = {} of String => Int32
  end

  {% for index in 1..40 %}
    def step{{index}}(value : Int32) : Int32
      @@steps_taken += 1
      @notes["#{PREFIX}{{index}}"] = value
      @list_of_entries << (value.odd? ? Credit.new(value) : Debit.new({{index}}))
      {% if index < 40 %}
        step{{index + 1}}(value + {{index}})
      {% else %}
        value
      {% end %}
    end

    def label{{index}} : String
      "shared label of the ledger, #{PREFIX} {{index}}"
    end
  {% end %}

  # Recursion that goes back and forth between early and late functions.
  def descend(depth : Int32) : Int32
    depth == 0 ? balance : ascend(depth - 1) + 1
  end

  def balance : Int32
    @list_of_entries.sum(&.amount)
  end

  def each_note(& : String, Int32 ->) : Nil
    @notes.each { |key, value| yield key, value }
  end

  def largest(default : T) : T | Int32 forall T
    @notes.values.max? || default
  end

  def checked_step(value : Int32) : Int32
    raise ArgumentError.new("negative #{value}") if value < 0
    step38(value)
  end

  def ascend(depth : Int32) : Int32
    depth == 0 ? balance : descend(depth - 1) + 1
  end

  def adder : Int32 -> Int32
    base = balance
    ->(number : Int32) { number + base + step40(1) }
  end
end

ledger = Ledger.new
puts ledger.step1(1)
puts ledger.balance, Ledger.steps_taken
puts ledger.label1, ledger.label40
puts ledger.descend(7)
total = 0
ledger.each_note { |key, value| total += value + key.size }
puts total
puts ledger.largest("none")
puts Ledger.new.largest("none")
puts (ledger.checked_step(-1) rescue "rescued")
puts ledger.checked_step(5)
puts ledger.adder.call(100)
puts Ledger.steps_taken
