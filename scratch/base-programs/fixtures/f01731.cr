require "prelude"

struct Int32
  include Enumerable(Int32)

  def each
    yield self
    yield self + 2
  end
end

1.map { |x| x * 0.5 }
