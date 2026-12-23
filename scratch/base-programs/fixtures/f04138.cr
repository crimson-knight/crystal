require "prelude"

class Foo
  @[ThreadLocal]
  @@var = 123

  def self.var
    @@var
  end

  def self.var=(@@var)
  end
end

Thread.new { Foo.var = 456 }.join

Foo.var
