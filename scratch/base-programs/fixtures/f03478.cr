class Class1
end

class Class2 < Class1
end

class Foo(T)
end

class Bar < Foo(Class2)
end

bar = Bar.new
bar.is_a?(Foo(Class1))
