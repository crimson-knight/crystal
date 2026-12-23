struct Foo
end

foo = Foo.new

x = {0, foo}
z = x[0]
x = {0, z}
