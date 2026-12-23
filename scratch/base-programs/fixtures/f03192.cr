lib Foo
  union Bar
    a : Int32
    b : Int16
    c : Int8
  end
end

x = Foo::Bar.new
