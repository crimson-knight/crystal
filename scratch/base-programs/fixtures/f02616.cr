module MyNamespace
  @[Deprecated]
  annotation Foo; end
end

@[MyNamespace::Foo]
def bar; end

bar
