struct Foo
end

foo = Foo.new

x = {a: 0, b: foo}
z = x[:a]
x = {a: 0, b: z}
