alias Json = Nil | Bool | Int32 | String | Array(Json) | Hash(String, Json)
class Box(T)
  alias Many = Array(Int32)
  private alias Hidden = Hash(String, Many)
  def many : Hidden
    {"a" => [1, 2]}
  end
end
@[Later("x")]
class Row
  def read : LaterType
    5
  end
end
annotation Later
end
alias LaterType = Int32
puts Box(String).new.many
x = [1, "a", nil, [true] of Json] of Json
puts x
