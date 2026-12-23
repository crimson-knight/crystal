struct NamedTuple
  def named_args
    T
  end
end

x = {a: 1, b: 1.5, c: 'a'}
x.named_args
