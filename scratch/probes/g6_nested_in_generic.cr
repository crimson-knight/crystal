class Box(T)
  class Inner
    @[Bounds(x: :non_nil)]
    def a(x : T)
      x
    end
  end
end
