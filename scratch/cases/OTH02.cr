@[Bounds(port: 1..2)]
def connect(*, port : Int32)
  raise ArgumentError.new("Invalid port") unless 1 <= port <= 2
  port
end
