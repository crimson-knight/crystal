class Reference
  def to_s : String
    {{ @type.name.stringify }}
  end
end

class Foo
end

class Bar < Foo
end

(Foo.new || Bar.new).to_s
