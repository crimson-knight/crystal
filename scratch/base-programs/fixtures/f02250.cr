class Foo(T)
  def self.new(&block : -> T)
    Foo(T).new
  end

  def initialize
  end

  def t
    T
  end
end

alias Rec = Nil | Array(Rec)

Foo.new { nil.as(Rec)}.t
