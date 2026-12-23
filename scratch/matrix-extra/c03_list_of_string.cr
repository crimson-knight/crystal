@[Bounds(mode: ["read", "write"] of String)]
def open(mode : String)
  mode
end
puts open("read")
