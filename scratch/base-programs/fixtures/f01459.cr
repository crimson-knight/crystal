module Serializable
  def initialize(never_called)
    {% @type.instance_vars %}
  end
end

class Element
  include Serializable

  @type : String
end

class Text < Element
  def initialize
  end
end

Text.new
