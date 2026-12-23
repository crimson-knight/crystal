lib Lib
  struct Foo
    x : Int32
  end

  type Bar = Foo
end

{{ {{ op }}(Lib::Bar) }}
