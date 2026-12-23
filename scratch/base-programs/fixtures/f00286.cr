module Moo
  class Foo
  end

  class Bar
    def initialize(&block : Int32 -> U) forall U
      block
    end
  end
end

z = nil
module Moo
  z = Bar.new { Foo.new }
end
z
