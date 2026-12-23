class Row
  macro finished
    @[Bounds(x: 1..LIMIT)]
    def read(x : Int32)
      x
    end
  end
  LIMIT = 0
end
puts Row.new.read(1)
