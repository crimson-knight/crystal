class Baz
  def foo : Foo
    {{ @type }}
  end
end

Baz.new.foo
