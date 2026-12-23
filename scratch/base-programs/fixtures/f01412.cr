def with_block
  yield
end

module A
  struct B
  end

  struct C
    @data : B = with_block { B.new }
  end
end

A::C.new.is_a?(A::C)
