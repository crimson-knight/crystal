class Foo
  def initialize
  end

  def self.allocate
    Pointer(UInt8).malloc(1_u64).as(self)
  end
end

Foo.new
