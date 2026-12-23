struct Tuple
  def self.types
    {{ T[0] }}
  end
end
Tuple(Nil, Int32).types
