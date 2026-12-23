alias Tree = Children
alias Children = Array(Tree)
LIMIT = ->(@[Deprecated] n : Int32) { Children.new(n).size }
p 1
