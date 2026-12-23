module Foo(T)
  def self.foo(&block : T -> )
    block
  end
end

Foo.foo { |x| }
