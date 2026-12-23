class Class
  def name : String
    {{ @type.name.stringify }}
  end
end

class Foo(T)
end

class Bar(T) < Foo(T)
end

Bar(Int32).new.as(Foo(Int32)).class.name
