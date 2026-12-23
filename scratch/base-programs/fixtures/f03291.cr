enum Foo
  FOO = 1
  BAR = 2

  def self.new(x : Int32)
    previous_def(2)
  end
end

Foo.new(1)
