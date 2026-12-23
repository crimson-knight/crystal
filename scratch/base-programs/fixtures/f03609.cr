class Foo
  def a : Int32
    {{ @type }}
    return 123
  end
end

Foo.new.a
