require "./module_lattice_digital_signature"

module Crystal::Beryl::Crypto::V1
  # ML-DSA-87, the module-lattice digital signature algorithm of FIPS 204
  # (final, August 2024) at security category 5, the parameter set
  # CNSA 2.0 names for signatures.
  #
  # ```
  # signing_key = Crystal::Beryl::Crypto::V1::MLDSA87::SigningKey.generate
  # signature = signing_key.sign("message") # 4,627 bytes
  #
  # verification_key = Crystal::Beryl::Crypto::V1::MLDSA87::VerificationKey.new(received_key) # 2,592 bytes
  # verification_key.verify("message", signature)                                    # => true
  # ```
  #
  # The code, shared by the three parameter sets, and the way it keeps the
  # private key out of branches and memory indexes are described in
  # `src/beryl/crypto/v1/module_lattice_digital_signature.cr`.
  module ModuleLatticeDigitalSignature87
    ModuleLatticeDigitalSignature.define_parameter_set(::Crystal::Beryl::Crypto::V1::ModuleLatticeDigitalSignature::ML_DSA_87)
  end

  # The common name of `ModuleLatticeDigitalSignature87`.
  alias MLDSA87 = ModuleLatticeDigitalSignature87
end
