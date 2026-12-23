class Foo
  def foo_m : Int32
    {{ @type }}.foo
  end

  def self.foo
    1
  end
end

class Bar < Foo
  def self.foo
    2
  end
end

(Bar.new || Foo.new).foo_m
