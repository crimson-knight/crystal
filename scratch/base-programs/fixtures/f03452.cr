require "./helper"
require "./shapes"
require "./user"
require "./bystander"
require "./counter"

user = User.new
list_of_shapes = [Circle.new] of Shape
puts user.literal
puts user.steps
puts user.computed
puts user.limit
puts user.point_y(Point.new(1, 2))
puts list_of_shapes.sum { |shape| user.area(shape) }
puts Bystander.new.answer
puts Counter.new.make_adder(4).call(1)
