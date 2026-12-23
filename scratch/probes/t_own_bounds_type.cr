module Mine
  struct Bounds
  end
  def self.a(b : Bounds)
    b
  end
end
Mine.a(Mine::Bounds.new)
