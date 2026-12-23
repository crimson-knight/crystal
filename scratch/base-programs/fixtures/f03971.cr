abstract struct Parent
  abstract def work(a : Int32, b : Int32)

  def get
    ->work(Int32, Int32)
  end
end

struct Child1 < Parent
  def work(a : Int32, b : Int32)
    a &+ b
  end
end

struct Child2 < Parent
  def work(a : Int32, b : Int32)
    a &- b
  end
end

Child1.new.as(Parent).get
