class Counter
  @@count = 0
  class_getter list_of_literals = [] of String
  class_getter list_of_symbols = [] of Symbol
  def self.bump : Int32
    @@count += 1
  end

  def self.count : Int32
    @@count
  end
end

class SideEffects
  class_property count = 0
end
LAZY = begin
  SideEffects.count += 1
  [1, 2, 3].map { |x| x * ARGV.size.succ }
end

class ProbeError < Exception
end

def small_add(a : Int32, b : Int32) : Int32
  a + b
end

def tiny_flag(x : Int32) : Bool
  x > 2
end

module Aaaa
  @[NoInline]
  def self.literal : String
    "shared literal"
  end

  @[NoInline]
  def self.work : Int32
    Counter.bump
    Counter.list_of_literals << "shared literal"
    Counter.list_of_symbols << :shared_symbol
    LAZY.sum + small_add(1, 2) + raise_probe(0)
  end

  @[NoInline]
  def self.adder_proc
    ->small_add(Int32, Int32)
  end

  @[NoInline]
  def self.raise_probe(x : Int32) : Int32
    raise ProbeError.new("probe #{x}") if tiny_flag(x)
    x
  end

  @[NoInline]
  def self.symbol : Symbol
    :shared_symbol
  end

  @[NoInline]
  def self.klass : Class
    Counter
  end
end

module Mmmm
  @[NoInline]
  def self.work : Int32
    Counter.bump
    Counter.list_of_literals << "shared literal"
    Counter.list_of_symbols << :shared_symbol
    LAZY.sum + small_add(3, 4)
  end

  @[NoInline]
  def self.literal : String
    "shared literal"
  end
end

module Zzzz
  @[NoInline]
  def self.literal : String
    "shared literal"
  end

  @[NoInline]
  def self.work : Int32
    Counter.bump
    Counter.list_of_literals << "shared literal"
    Counter.list_of_symbols << :shared_symbol
    LAZY.sum + small_add(5, 6)
  end

  @[NoInline]
  def self.adder_proc
    ->small_add(Int32, Int32)
  end

  @[NoInline]
  def self.catch_probe(x : Int32) : String
    Aaaa.raise_probe(x).to_s
  rescue ex : ProbeError
    "caught #{ex.class.name}: #{ex.message}"
  end

  @[NoInline]
  def self.symbol : Symbol
    :shared_symbol
  end

  @[NoInline]
  def self.klass : Class
    Counter
  end
end

# Each probe function is called both by the main program and by a proc's
# function: called from two clusters, it is a root of its own, placed by
# its name.
list_of_work = [->Aaaa.work, ->Mmmm.work, ->Zzzz.work]
list_of_literals = [->Aaaa.literal, ->Mmmm.literal, ->Zzzz.literal]
list_of_adders = [->Aaaa.adder_proc, ->Zzzz.adder_proc]
list_of_symbols = [->Aaaa.symbol, ->Zzzz.symbol]
list_of_classes = [->Aaaa.klass, ->Zzzz.klass]
catch_probe = ->Zzzz.catch_probe(Int32)
puts Aaaa.work + Mmmm.work + Zzzz.work
puts list_of_work.sum(&.call)
puts "count=#{Counter.count} side_effects=#{SideEffects.count}"
puts "work_literals_same=#{Counter.list_of_literals.all?(&.same?(Counter.list_of_literals.first))} work_symbols_same=#{Counter.list_of_symbols.uniq.size == 1}"
puts "same_literal_a_z=#{Aaaa.literal.same?(list_of_literals[2].call) && list_of_literals[0].call.same?(Zzzz.literal)} a_m=#{Aaaa.literal.same?(list_of_literals[1].call) && list_of_literals[0].call.same?(Mmmm.literal)}"
puts "proc_call=#{Aaaa.adder_proc.call(2, 3)} #{list_of_adders[1].call.call(4, 5)} #{list_of_adders[0].call.call(6, 7)} #{Zzzz.adder_proc.call(8, 9)}"
puts Zzzz.catch_probe(1)
puts catch_probe.call(5)
puts "symbol_equal=#{Aaaa.symbol == list_of_symbols[1].call && list_of_symbols[0].call == Zzzz.symbol} #{Zzzz.symbol}"
puts "class_same=#{Aaaa.klass == list_of_classes[1].call && list_of_classes[0].call == Zzzz.klass} #{Zzzz.klass.name}"
