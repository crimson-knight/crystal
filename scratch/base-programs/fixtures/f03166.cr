require "prelude"

module Foo
  def self.foo
    1
  end

  A = foo
end

class Bar
  def bar
    Foo::A
  end
end

Bar.new.bar
