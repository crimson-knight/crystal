class First
  macro finished
    @[Bounds(x: 1..2)]
  end
end
class Second
  macro finished
    def read(x : Int32) : Int32
      x
    end
  end
end
puts {{ Second.methods.first.annotation(Crystal::MethodBounds) ? "bounded" : "plain" }}
puts Second.new.read(1)
