require "prelude"

class Foo
  def self.foo
    ->{ self.bar }.closure?
  end

  def self.bar
  end
end

Foo.foo
