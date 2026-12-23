require "prelude"

record Point, x : Int32, y : Int32 do
  def +(other : Point) : Point
    Point.new(x + other.x, y + other.y)
  end
end

abstract class Shape
  @@created = 0

  def self.created
    @@created
  end

  def initialize(@origin : Point)
    @@created += 1
  end

  abstract def area : Int32
  abstract def label : String

  def describe : String
    "#{label} at #{@origin.x},#{@origin.y} with area #{area}"
  end
end

{% for index in 1..24 %}
  class Shape{{index}} < Shape
    SIDE = {{index}}

    def area : Int32
      SIDE * SIDE + Registry{{index}}.bonus
    end

    def label : String
      "shape{{index}}"
    end
  end

  module Registry{{index}}
    @@visits = 0

    def self.bonus : Int32
      @@visits += 1
      {% if index > 1 %}
        Registry{{index - 1}}.bonus + 1
      {% else %}
        1
      {% end %}
    end

    def self.visits : Int32
      @@visits
    end
  end

  struct Box{{index}}(T)
    def initialize(@content : T, @corner : Point)
    end

    def unwrap : {T, Point}
      {@content, @corner + Point.new({{index}}, {{index}})}
    end
  end
{% end %}

class Tally(T)
  def initialize
    @counts = Hash(T, Int32).new(0)
  end

  def add(item : T) : Nil
    @counts[item] += 1
  end

  def report : String
    @counts.to_a.sort_by! { |pair| pair[0].to_s }.map { |(item, count)| "#{item}=#{count}" }.join(",")
  end
end

def risky(number : Int32) : Int32 | String
  raise ArgumentError.new("odd #{number}") if number.odd?
  number > 2 ? "big" : number
end

list_of_shapes = [] of Shape
{% for index in 1..24 %}
  list_of_shapes << Shape{{index}}.new(Point.new({{index}}, {{index * 2}}))
{% end %}

total_area = list_of_shapes.sum(&.area)
puts list_of_shapes.first.describe, list_of_shapes.last.describe, total_area, Shape.created
puts Registry1.visits, Registry24.visits

content, corner = Box7(String).new("seven", Point.new(1, 2)).unwrap
nested, nested_corner = Box12(Box3(Int32)).new(Box3(Int32).new(3, Point.new(0, 0)), Point.new(5, 5)).unwrap
puts content, corner.x, corner.y, nested.unwrap[0], nested.unwrap[1].y, nested_corner.x

tally_of_labels = Tally(String).new
tally_of_sides = Tally(Int32).new
list_of_shapes.each do |shape|
  tally_of_labels.add(shape.label[0, 6])
  tally_of_sides.add(shape.area % 3)
end
puts tally_of_labels.report, tally_of_sides.report

offset = 10
add_offset = ->(number : Int32) { number + offset }
puts (1..4).map { |number| (value = risky(number)).is_a?(Int32) ? add_offset.call(value) : value rescue "rescued" }.inspect

# A union whose size comes from a struct inside a tuple: a module created
# after others were freed must lay it out as large as the first modules.
record Wide, first : Int64, second : Int64, third : Int64, fourth : Int64 do
  def sum : Int64
    first + second + third + fourth
  end
end

class Shelf(T)
  @last : {T, Int32}?

  def initialize
    @slots = {} of String => T
  end

  def put(key : String, value : T) : Nil
    @slots[key] = value
    @last = {value, @slots.size}
  end

  def last : {T, Int32}?
    @last
  end

  def first_entry : {String, T}?
    @slots.first?
  end
end

shelf = Shelf(Wide).new
puts shelf.last.inspect
{% for index in 1..6 %}
  shelf.put("slot{{index}}", Wide.new({{index}}_i64, 2_i64, 3_i64, 4_i64))
{% end %}
if last = shelf.last
  puts last[0].sum, last[1]
end
if first_entry = shelf.first_entry
  puts first_entry[0], first_entry[1].sum
end
