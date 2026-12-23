class Foo
  macro method_added(d)
    def {{d.name.id}}
      1
    end
  end

  def foo
    nil
  end
end

Foo.new.foo
