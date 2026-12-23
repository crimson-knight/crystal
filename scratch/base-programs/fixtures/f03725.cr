require "prelude"

module Foo
end

class GenericFoo(T)
  include Foo
end

class ArrayFoo
  include Foo
end

class SubArrayFoo < ArrayFoo
end

puts [] of Foo
puts [GenericFoo(String).new] of Foo
nil
