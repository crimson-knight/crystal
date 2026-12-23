class Foo
  def bar(*args) : Int32
    {{ @type }}
    args[0] &+ args[1] &+ args[2]
  end
end

Foo.new.bar(1, 2, 3)
