module Foo(T)
  @@bar = 1

  def self.bar
    @@bar
  end
end

Foo.bar
