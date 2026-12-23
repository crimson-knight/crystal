def bar(foo = false)
end

bar(**{foo: true, baz: true})
