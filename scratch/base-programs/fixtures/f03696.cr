class Foo
  macro method_missing(call)
    def {{call.name}}
      {{call.name.stringify}}
    end
  end
end

Foo.new.bar
