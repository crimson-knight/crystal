class MyGeneric(T)
  def self.hallo
    1
  end
end

MyGeneric(String).responds_to? :hallo
