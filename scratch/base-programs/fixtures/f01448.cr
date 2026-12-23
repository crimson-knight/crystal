struct Proc
  def self.new(&block : self)
    block
  end
end

class Foo
  def initialize
    @proc = Proc(Void).new { 1 }
  end
end

Foo.new.@proc
