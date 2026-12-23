require "prelude"

ENV["FOO"] = "BAR"

class Foo
  @@x = ENV["FOO"]

  def self.x
    @@x
  end
end

w = Foo.x
z = Foo.x
z
