class Foo
  def bar
    1
  end

  def first_method_name : String
    {{ @type.methods.map(&.name.stringify).first }}
  end
end

Foo.new.first_method_name
