lib LibFoo
  struct Coco
    x : Int32
  end
end

x = LibFoo::Coco.new
c = x || 0
c.is_a?(LibFoo::Coco)
