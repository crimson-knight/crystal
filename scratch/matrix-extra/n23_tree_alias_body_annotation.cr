alias Tree = Children
alias Children = Array(Tree)

def spare(n : Int32) : Int32
  @[Deprecated]
  y = 1
  Children.new(n).size
end
p 1
