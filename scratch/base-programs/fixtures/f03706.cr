require "prelude"

module Moo
end

class Foo
  include Moo

  def foo
    1
  end
end

struct Pointer
  def each
    yield value
  end
end

a = Pointer(Moo).malloc(1_u64)
a.value = Foo.new
x = nil
a.each do |io|
  x = io
end
x.not_nil!.foo
