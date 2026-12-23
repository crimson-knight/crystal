class Foo(T)
end

alias Rec = String | Foo(Rec)

def command(request : Foo(Rec))
  1
end

foo = Foo(Rec).new
command(foo)
