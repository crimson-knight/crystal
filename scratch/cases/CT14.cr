class Box(T)
  @[Bounds(x: :non_nil)]
  def take(x : T.class) : Nil
  end
end
