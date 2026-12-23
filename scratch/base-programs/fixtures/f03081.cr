module Moo
  @@var = 1

  def var
    @@var
  end

  def self.var=(@@var)
  end
end

class Foo
  include Moo
end

Moo.var = 2

Foo.new.var
