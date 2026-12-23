require "prelude"

module GC
  def self.add_finalizer(object : T)
    object.responds_to?(:finalize)
  end
end

abstract class Foo
  ALL = Pointer(Foo).malloc(1_u64)

  macro inherited
    ALL.value = new
  end
end

class Bar < Foo
end
