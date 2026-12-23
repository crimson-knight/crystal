struct NamedTuple
  def keys
    {{ T.keys.map(&.stringify)[1] }}
  end
end

{x: 10, y: 2}.keys
