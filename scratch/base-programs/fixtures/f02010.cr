struct Slice(T)
  def initialize(pointer : T*, size : Int32, *, read_only : Bool)
  end

  @[Primitive(:slice_literal)]
  def self.literal(*args)
  end
end
