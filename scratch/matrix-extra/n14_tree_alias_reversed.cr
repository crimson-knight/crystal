alias Children = Array(Tree)
alias Tree = Children

def spare(@[Deprecated] n : Int32) : Int32
  Children.new(n).size
end
p 1
