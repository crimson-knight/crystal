alias Tree = MissingFirst
alias Children = MissingSecond
def spare(@[Deprecated] n : Int32) : Int32
  Children.new(n).size
end
p 1
