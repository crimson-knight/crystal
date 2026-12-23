struct Tuple
  def self.foo
    {{ T.class_name }}
  end
end
Tuple(Nil, Int32).foo
