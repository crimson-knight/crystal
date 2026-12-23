struct Union
  def self.foo
    {{ T.class_name }}
  end
end
Union(Nil, Int32).foo
