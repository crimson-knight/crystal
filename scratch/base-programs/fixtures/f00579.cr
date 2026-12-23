class Foo
  @@x : Int32?

  def self.x
    @@x
  end
end

class Bar < Foo
  @@x = 42
end

Bar.x
