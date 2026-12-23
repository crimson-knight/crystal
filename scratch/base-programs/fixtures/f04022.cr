class Holder
end

struct Wrapper
  def to_unsafe
    Holder.new
  end
end

lib LibProbe
  fun probe(count : Int32, ...) : Int32
end

LibProbe.probe(1, Wrapper.new)
