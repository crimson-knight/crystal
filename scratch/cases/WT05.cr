enum Color
  Wrong
end

@[Bounds(x: :nilable)]
def take(x : Bool | String | Char | Color | Nil)
  x
end
