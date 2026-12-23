class Foo
  def bar(foo = 1) : Int32
    {{ @type }}
    foo &+ 2
  end
end

Foo.new.bar
