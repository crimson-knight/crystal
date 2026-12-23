@[Link("c")]
lib LibThing
  @[Packed]
  struct Pair
    a : UInt8
    b : Int32
  end
  @[Raises]
  fun abs(value : Int32) : Int32
  type Handle = Int32
end
@[Flags]
enum Mode : UInt8
  @[Deprecated("x")]
  Read
  Write
  @[AlwaysInline]
  def both?
    read? && write?
  end
end
puts LibThing.abs(-4)
puts sizeof(LibThing::Pair)
puts (Mode::Read | Mode::Write).both?
