require "prelude"

abstract class Shape
  abstract def area : Int32

  def describe : String
    "#{self.class.name} #{area}"
  end
end

class Square < Shape
  def initialize(@side : Int32)
  end

  def area : Int32
    @side * @side
  end
end

class Strip < Shape
  def initialize(@length : Int32)
  end

  def area : Int32
    @length
  end
end

class Ledger
  def initialize
    @entries = [] of String
  end

  def record(shape : Shape) : Nil
    offset = @entries.size
    label = ->(text : String) { "#{offset}:#{text}" }
    @entries << label.call(shape.describe)
  end

  def report : String
    @entries.join(",")
  end
end

module Sizes
  def self.largest(list_of_shapes : Array(Shape)) : Int32
    list_of_shapes.max_of(&.area)
  end

  def self.count_of_squares(list_of_shapes : Array(Shape)) : Int32
    list_of_shapes.count(&.is_a?(Square))
  end
end

list_of_shapes = [Square.new(3), Strip.new(5)] of Shape
# more shapes
ledger = Ledger.new
list_of_shapes.each { |shape| ledger.record(shape) }
puts ledger.report, Sizes.largest(list_of_shapes), Sizes.count_of_squares(list_of_shapes)
