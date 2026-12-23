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
  def report
    {{ @type.methods.find(&.name.==("read")).annotation(Crystal::MethodBounds) ? "bounded" : "plain" }}
  end
end
puts Second.new.read(1)
puts Second.new.report
