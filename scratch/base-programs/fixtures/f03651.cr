require "prelude"

struct Int32
  def self.foo
    10
  end
end

class Foo(T)
  @x : T = T.foo

  def default
    {{@type.instance_vars.first.default_value}}
  end
end

Foo(Int32).new.default
