lib Lib
  @[Flags]
  enum Foo
    None
    Dummy
    All = 50
  end
end

Lib::Foo::None.value
