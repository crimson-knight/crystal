module Moo
  enum Color
    Red
  end

  abstract class Foo
    def initialize(color : Color = :red)
    end
  end
end

class Bar < Moo::Foo
end

Bar.new
