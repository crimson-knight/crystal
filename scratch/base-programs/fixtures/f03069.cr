require "prelude"

class Foo
  @@var = [1, 2, 4]

  def self.var
    @@var
  end
end

Foo.var.size
