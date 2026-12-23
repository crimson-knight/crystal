module Foo
  @@x : Int32 = begin
    y = 1
  end

  def self.x
    @@x
  end
end

Foo.x
