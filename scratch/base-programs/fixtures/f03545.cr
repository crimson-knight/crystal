class Foo
  def foo : Int32
    {{ @type }}
    a = {{ 1 }}
  end
end

Foo.new.foo
