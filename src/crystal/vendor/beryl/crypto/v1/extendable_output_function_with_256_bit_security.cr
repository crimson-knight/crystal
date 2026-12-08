require "./extendable_output_function"

module Crystal::Beryl::Crypto::V1
  # SHAKE256 (FIPS 202 §6.2): an extendable-output function with 256 bits
  # of security, rate 136 bytes.
  #
  # ```
  # Crystal::Beryl::Crypto::V1::SHAKE256.hexdigest("", 32)
  # # => "46b9dd2b0ba88d13233b3feb743eeb243fcd52ea62b81b82b50c27646ed5762f"
  # ```
  class ExtendableOutputFunctionWith256BitSecurity < ExtendableOutputFunction
    extend ExtendableOutputFunction::ClassMethods

    # The number of bytes absorbed per permutation.
    RATE = 136

    def block_size : Int32
      RATE
    end
  end

  # The common name of `ExtendableOutputFunctionWith256BitSecurity`.
  alias SHAKE256 = ExtendableOutputFunctionWith256BitSecurity
end
