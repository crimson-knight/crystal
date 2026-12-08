require "./module_lattice_digital_signature"

module Crystal::Beryl::Crypto::V1
  # ML-DSA-65, the module-lattice digital signature algorithm of FIPS 204
  # (final, August 2024) at security category 3.
  #
  # ```
  # signing_key = Crystal::Beryl::Crypto::V1::MLDSA65::SigningKey.generate
  # signature = signing_key.sign("message") # 3,309 bytes
  #
  # verification_key = Crystal::Beryl::Crypto::V1::MLDSA65::VerificationKey.new(received_key) # 1,952 bytes
  # verification_key.verify("message", signature)                                    # => true
  # ```
  #
  # The code, shared by the three parameter sets, and the way it keeps the
  # private key out of branches and memory indexes are described in
  # `src/beryl/crypto/v1/module_lattice_digital_signature.cr`.
  module ModuleLatticeDigitalSignature65
    ModuleLatticeDigitalSignature.define_parameter_set(::Crystal::Beryl::Crypto::V1::ModuleLatticeDigitalSignature::ML_DSA_65)
  end

  # The common name of `ModuleLatticeDigitalSignature65`.
  alias MLDSA65 = ModuleLatticeDigitalSignature65
end
