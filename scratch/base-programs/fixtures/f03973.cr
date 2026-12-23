class Foo
  def initialize(@proc : Proc(Bar, Nil))
  end
end

module Bar
end

class Baz
  include Bar
end

module Moo
  def self.test(bar : Bar)
    if bar.is_a? Baz
      test bar
    end
  end

  def self.test(baz : Baz)
  end
end

Foo.new(->Moo.test(Bar))
