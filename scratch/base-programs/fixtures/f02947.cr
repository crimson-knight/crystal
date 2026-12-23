class Foo
  def self.foo
    1
  end
end

class Bar
  def self.bar
    2
  end
end

foobar = Bar || Foo
case foobar
when Foo.class
  foobar.foo
when Bar.class
  foobar.bar
else
  3
end
