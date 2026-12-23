class Foo
  def self.initialize
    @d = 5
  end

  def test
    @d
  end
end

Foo.new.test
