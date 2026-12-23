class Foo
  def foo
    ->{ ->{ self } }
  end
end

Foo.new.foo
