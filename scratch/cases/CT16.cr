class Holder(T)
  @[Bounds(item: :non_nil)]
  def put(item : T)
  end
end
p Holder(Int32?).new.put(nil)
