  module Moo
  end
  def moo
    {{ Moo.instance_vars.stringify }}
  end
  moo
