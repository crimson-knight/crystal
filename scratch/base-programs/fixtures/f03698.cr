class A
  macro method_missing(call)
    {{call.named_args[0].value}} &+
      {{call.named_args[1].value}}
  end
end

a = A.new
a.b("@x": 1, Y: 2)
