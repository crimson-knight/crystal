class Klass
  def self.f(arg)
  end

  @a  : Proc(String, Nil) = ->f(String)
end
