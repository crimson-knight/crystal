require "prelude"

lib LibC
  type Foo = Int64[8]
end

class Bar
  def initialize
    @foo = uninitialized LibC::Foo
  end
end

Bar.new.inspect
