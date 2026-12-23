enum Color
  Red
  Green
  Blue
end

class Foo
  @@x : Color = :red

  def self.x
    @@x
  end
end

Foo.x
