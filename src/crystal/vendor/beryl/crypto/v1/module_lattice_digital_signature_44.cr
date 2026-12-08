require "./module_lattice_digital_signature"

module Crystal::Beryl::Crypto::V1
  # ML-DSA-44, the module-lattice digital signature algorithm of FIPS 204
  # (final, August 2024) at security category 2.
  #
  # ```
  # signing_key = Crystal::Beryl::Crypto::V1::MLDSA44::SigningKey.generate
  # signature = signing_key.sign("message") # 2,420 bytes
  #
  # verification_key = Crystal::Beryl::Crypto::V1::MLDSA44::VerificationKey.new(received_key) # 1,312 bytes
  # verification_key.verify("message", signature)                                    # => true
  # ```
  #
  # The code, shared by the three parameter sets, and the way it keeps the
  # private key out of branches and memory indexes are described in
  # `src/beryl/crypto/v1/module_lattice_digital_signature.cr`.
  module ModuleLatticeDigitalSignature44
    ModuleLatticeDigitalSignature.define_parameter_set(::Crystal::Beryl::Crypto::V1::ModuleLatticeDigitalSignature::ML_DSA_44)
  end

  # The common name of `ModuleLatticeDigitalSignature44`.
  alias MLDSA44 = ModuleLatticeDigitalSignature44
end
