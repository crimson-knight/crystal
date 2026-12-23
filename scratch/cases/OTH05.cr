@[Bounds(mode: [1, 2])]
def pick(mode : Int32)
  raise ArgumentError.new("Invalid mode") unless mode >= 1
  mode
end
