annotation Ann
end

@[Ann(1)]
class Parent(T)
end

class Child < Parent(Int32)
end

{{ Child.superclass.annotations(Ann)[0][0] }}
