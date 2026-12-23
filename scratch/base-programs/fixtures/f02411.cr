class Foo
  @foo : Int32 = 0
end
alias BadArray = Int32[offsetof(Foo, @foo)]
