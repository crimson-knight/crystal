class Foo
  def foo
    ->(a : Int32) { a }
  end
end

Foo.new.foo.call(1)
