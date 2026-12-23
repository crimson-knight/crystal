lib LibFoo
  struct S
    callback : ->
  end
end

s = LibFoo::S.new
s.callback = nil
