struct Proc
  def self.new(&block : self)
    block
  end
end
