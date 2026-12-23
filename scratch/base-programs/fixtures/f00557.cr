class Foo
  @@x : Int32
  @@x : Int32 | Float64
  @@x = 1

  def self.x
    @@x
  end
end

Foo.x
