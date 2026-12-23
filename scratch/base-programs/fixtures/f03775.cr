struct NamedTuple
  def self.foo
    {{ T.class_name }}
  end
end
NamedTuple(x: Nil, y: Int32).foo
