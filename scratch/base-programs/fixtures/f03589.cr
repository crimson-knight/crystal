enum Foo
  X
end

@[Flags]
enum Bar
  Y
end

{{ Enum.subclasses.includes?(Foo) && Enum.subclasses.includes?(Bar) }}
