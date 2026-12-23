x = Bar.bar

enum Foo
  A = 1
end

class Bar
  def self.bar
    Foo::A
  end
end

x
