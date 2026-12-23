class Class
  def name : String
    {{ @type.name.stringify }}
  end
end

class Foo(T); end
class Bar(T) < Foo(T); end

x = Foo(String)
x = Bar(Int32)
x.name
