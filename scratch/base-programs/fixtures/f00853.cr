struct NamedTuple(T)
  def self.foo(**options : **T)
  end
end

NamedTuple(x: Int32, y: Char).foo(x: 1, y: true)
