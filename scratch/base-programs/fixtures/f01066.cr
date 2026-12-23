class Foo
  macro method_added(d)
    def self.{{d.name.downcase.id}}
      1
    end
  end

  def foo; end
end

Foo.foo
