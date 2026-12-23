annotation Limit
end
alias Bounds = Limit
@[Bounds(5)]
class Row
  @[Bounds(6)]
  def read
    7
  end
end
puts {{ Row.annotation(Limit)[0] }}
puts Row.new.read
