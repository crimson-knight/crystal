struct NamedTuple
  def y
    {{ T[:y] }}
  end
end

{x: 10, y: 'a'}.y
