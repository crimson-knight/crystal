def foo
  yield
end

class Foo
  Const = 123

  def self.bar : Int32
    {{ @type }}
    foo { Const }
  end
end

Foo.bar
