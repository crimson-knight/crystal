class Row
  @[Limit(x: 1..2)]
  @x : Int32 = 1
end
alias Limit = Bounds
