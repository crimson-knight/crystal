struct Foo(T)
end

alias Bar = Foo(Int32)

module Bar::X
end
