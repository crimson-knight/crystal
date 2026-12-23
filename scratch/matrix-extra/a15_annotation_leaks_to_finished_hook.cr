annotation Mark
end
class First
  macro finished
    @[Mark(1)]
  end
end
class Second
  macro finished
    def read
      1
    end
  end
end
puts {{ Second.methods.map(&.annotations.size).stringify }}
puts Second.new.read
