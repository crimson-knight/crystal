module Mine
  annotation Foo
  end
  enum E
    A
    @[Foo]
    B
  end
end
p 1
