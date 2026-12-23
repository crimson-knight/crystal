macro take(x)
  1
end
def go
  [1].map { take(begin
    @[Deprecated]
    y = 1
  end) }
end
p go
