require "prelude"

class Class1
  def foo
    1
  end
end

class Class2 < Class1
  def foo
    2
  end
end

module Foo
  alias Callback = Class1 ->
  @@callbacks = Hash(String, Callback).new
  def self.add(name, &block : Callback)
    @@callbacks[name] = block
  end

  def self.call
    @@callbacks.each_value(&.call(Class2.new))
  end
end

class Global
  @@x = 0

  def self.x=(@@x)
  end

  def self.x
    @@x
  end
end

Foo.add("foo") do |a|
  Global.x = a.foo
end

Foo.call

Global.x
