require "prelude"

lib LibFoo
  struct Struct
    x : Int64
    y : Int16
  end

  fun foo(s : Struct)
end

module Moo
  def self.moo
    s = LibFoo::Struct.new
    LibFoo.foo(s)
  end
end

Moo.moo
