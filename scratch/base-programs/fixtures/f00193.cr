class Foo
  @@x : Int64 = 0_i64

  def self.x
    @@x = 10
    @@x
  end
end

Foo.x
