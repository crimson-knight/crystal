@[Bounds(mode: %w(read write))]
def open(mode : String)
  mode
end
puts open("read")
