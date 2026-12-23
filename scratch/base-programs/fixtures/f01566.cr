class Foo
  def foo : Int32
    {{ @type}}
    'a'
  end
end

Foo.new.foo
