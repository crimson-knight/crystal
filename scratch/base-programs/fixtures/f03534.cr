require "./macros"
require "./model"
require "./bystander"

mode = ARGV[0]? || ""
model = Model.new(mode == "boom" ? 1000 : 0)
puts model.total
puts model.answer
puts model.narrow(mode == "cast" ? "text" : 3)
puts model.boom
puts Bystander.new.answer
