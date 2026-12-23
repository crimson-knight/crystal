annotation Ann
end

class Foo
  macro getter(decl)
    @{{decl.var.id}} : {{decl.type.id}}

    def {{decl.var.id}} : {{decl.type.id}}
      @{{decl.var.id}}
    end
  end

  # Some description
  @[Ann]
  getter name : String?
end
