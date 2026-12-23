module Foo
  @@foo = 1

  def self.foo
    @@foo
  end
end

Foo.foo
