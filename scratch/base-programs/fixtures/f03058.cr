class Class
  def name : String
    {{ @type.name.stringify }}
  end
end

class Foo; end
class Bar(T) < Foo; end

x = Foo
x = Bar(Int32)
x.name
