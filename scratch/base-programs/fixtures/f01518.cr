lib LibFoo
  struct Bar
    x : Foo*
  end

  struct Foo
    x : Int32
  end
end

LibFoo::Bar.new.x
