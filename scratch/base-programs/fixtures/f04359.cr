class Foo(T)
end

alias Bar = Foo(Bar)?

{{ Bar.nilable? ? 1 : 'a' }}
