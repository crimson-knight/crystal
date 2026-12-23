module Core
end

class Base(T)
  include Core
end

class Foo < Base(String)
end

class Bar < Base(Int32)
end

class Class
  def name : String
    {{ @type.name.stringify }}
  end
end

Foo.new.as(Core).class.name
