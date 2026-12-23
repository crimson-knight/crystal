struct Proc
  def partial
    -> do
      self
    end
  end
end

-> { }.partial.call
