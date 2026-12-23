lib LibC
  struct Foo
    a : Int32
  end

  struct Bar
    include Foo
  end
end

LibC::Bar.new.a
