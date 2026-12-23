# E1, D6a — expect all accept the discarded macro argument as data
@[Bounds(valid: :non_nil)]
def sentinel(valid : Bool) : Bool
  valid
end

macro discard_it(x)
  42
end

def preview
  discard_it(begin
    @[Bounds(x: 3..4)]
    9
  end)
end

preview
