# E14, D20 — expect all reject the named default MODE absent from the allowed list
MODE = "blue"

@[Bounds(mode: ["red", "gold"])]
def color_for(mode : String = MODE) : String
  raise ArgumentError.new("Invalid mode") unless mode == "red" || mode == "gold"
  mode
end
