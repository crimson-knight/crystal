def a
  [1].each do |v|
    begin
      @[Bounds(x: 1..2)]
      v
    ensure
      1
    end
  end
end
