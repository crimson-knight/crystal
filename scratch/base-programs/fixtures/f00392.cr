def foo(x : Int32)
end

def foo(x : Char)
end

foo(1 ? nil : (1 || 'a'))
