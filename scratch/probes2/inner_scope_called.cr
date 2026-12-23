module M
  annotation Mark
  end
  class A
    def self.x
      @[Mark]
      y = 1
    end
  end
end
M::A.x
