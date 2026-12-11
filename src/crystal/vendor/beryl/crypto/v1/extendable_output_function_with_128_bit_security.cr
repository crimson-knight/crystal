require "./extendable_output_function"

module Crystal::Beryl::Crypto::V1
  # SHAKE128 (FIPS 202 §6.2): an extendable-output function with 128 bits
  # of security, rate 168 bytes.
  #
  # ```
  # Crystal::Beryl::Crypto::V1::SHAKE128.hexdigest("", 32)
  # # => "7f9c2ba4e88f827d616045507605853ed73b8093f6efbc88eb1a6eacfa66ef26"
  #
  # reader = Crystal::Beryl::Crypto::V1::SHAKE128.new.update("a seed")
  # reader.squeeze(16) # the first 16 bytes
  # reader.squeeze(16) # the next 16
  # ```
  class ExtendableOutputFunctionWith128BitSecurity < ExtendableOutputFunction
    extend ExtendableOutputFunction::ClassMethods

    # The number of bytes absorbed per permutation.
    RATE = 168

    def block_size : Int32
      RATE
    end
  end

  # The common name of `ExtendableOutputFunctionWith128BitSecurity`.
  alias SHAKE128 = ExtendableOutputFunctionWith128BitSecurity
end
