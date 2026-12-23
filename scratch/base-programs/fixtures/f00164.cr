annotation Ann
end

@[Ann(1)]
class Parent(T)
end

class Child < Parent(Int32)
end

{{ Child.superclass.annotation(Ann)[0] }}
