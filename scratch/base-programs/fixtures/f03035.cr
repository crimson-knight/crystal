class Singleton
  @@instance = new

  def initialize
    @msg = "Hello"
  end

  def msg
    @msg
  end

  def self.get_instance
    @@instance
  end
end

Singleton.get_instance.msg
