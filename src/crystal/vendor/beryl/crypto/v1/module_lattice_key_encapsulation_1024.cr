require "./module_lattice_key_encapsulation"

module Crystal::Beryl::Crypto::V1
  # ML-KEM-1024, the module-lattice key-encapsulation mechanism of FIPS 203
  # (final, August 2024) with k = 4, η₁ = η₂ = 2, d_u = 11 and d_v = 5:
  # security category 5, the parameter set CNSA 2.0 names for key
  # establishment.
  #
  # ```
  # decapsulation_key = Crystal::Beryl::Crypto::V1::MLKEM1024::DecapsulationKey.generate
  # send(decapsulation_key.encapsulation_key.to_slice) # 1,568 bytes
  #
  # # The other side:
  # encapsulation_key = Crystal::Beryl::Crypto::V1::MLKEM1024::EncapsulationKey.new(received_key)
  # encapsulation = encapsulation_key.encapsulate
  # send(encapsulation.ciphertext) # 1,568 bytes
  # encapsulation.shared_secret    # 32 bytes
  #
  # # Back on the first side:
  # decapsulation_key.decapsulate(received_ciphertext) # the same 32 bytes
  # ```
  #
  # The expanded decapsulation key is 3,168 bytes. The code, shared with
  # `ModuleLatticeKeyEncapsulation768`, and the way it keeps secrets out of
  # branches and memory indexes are described in
  # `src/beryl/crypto/v1/module_lattice_key_encapsulation.cr`.
  module ModuleLatticeKeyEncapsulation1024
    ModuleLatticeKeyEncapsulation.define_parameter_set("ML-KEM-1024", vector_length: 4, u_bit_count: 11, v_bit_count: 5)
  end

  # The common name of `ModuleLatticeKeyEncapsulation1024`.
  alias MLKEM1024 = ModuleLatticeKeyEncapsulation1024
end
