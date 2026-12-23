# E14, D20 — expect all reject default TITLE with length 3 outside 1..2 before any output
TITLE = "abc"

@[Bounds(title: 1..2)]
def heading(title : String = TITLE) : String
  raise ArgumentError.new("Invalid title") unless 1 <= title.size <= 2
  title
end
