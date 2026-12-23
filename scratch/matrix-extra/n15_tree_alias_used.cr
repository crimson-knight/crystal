alias Tree = Children
alias Children = Array(Tree)

def spare(@[Deprecated] n : Int32) : Int32
  Children.new(n).size
end
p Tree
p Children
