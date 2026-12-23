struct Foo
end

f = Foo.new || nil
f.nil? ? 1 : 2
