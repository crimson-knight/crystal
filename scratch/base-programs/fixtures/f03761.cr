struct NamedTuple
  def my_size
    {{ T.size }}
  end
end

{x: 10, y: 20}.my_size
