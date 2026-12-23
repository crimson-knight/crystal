require "prelude"

class Foo
  def self.foo
    ->{ bar }.closure?
  end

  def self.bar
  end
end

Foo.foo
