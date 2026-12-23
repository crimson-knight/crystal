class Row
  def size
    1
  end
  macro finished
    def other
      2
    end
    @[Bounds(x: 5..1, nonsense: 3)]
  end
end
