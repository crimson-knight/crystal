require "prelude"

fun __crystal_malloc_atomic(size : UInt32) : Void*
  x = uninitialized Void*
  x
end

class Foo
end

class Bar
  def initialize
    yield
  end
end

A = Foo.new

Bar.new { }

A
