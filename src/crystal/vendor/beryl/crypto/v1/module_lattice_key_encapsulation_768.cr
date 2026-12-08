require "./module_lattice_key_encapsulation"

module Crystal::Beryl::Crypto::V1
  # ML-KEM-768, the module-lattice key-encapsulation mechanism of FIPS 203
  # (final, August 2024) with k = 3, η₁ = η₂ = 2, d_u = 10 and d_v = 4:
  # security category 3.
  #
  # ```
  # decapsulation_key = Crystal::Beryl::Crypto::V1::MLKEM768::DecapsulationKey.generate
  # send(decapsulation_key.encapsulation_key.to_slice) # 1,184 bytes
  #
  # # The other side:
  # encapsulation_key = Crystal::Beryl::Crypto::V1::MLKEM768::EncapsulationKey.new(received_key)
  # encapsulation = encapsulation_key.encapsulate
  # send(encapsulation.ciphertext) # 1,088 bytes
  # encapsulation.shared_secret    # 32 bytes
  #
  # # Back on the first side:
  # decapsulation_key.decapsulate(received_ciphertext) # the same 32 bytes
  # ```
  #
  # The expanded decapsulation key is 2,400 bytes. The code, shared with
  # `ModuleLatticeKeyEncapsulation1024`, and the way it keeps secrets out of
  # branches and memory indexes are described in
  # `src/beryl/crypto/v1/module_lattice_key_encapsulation.cr`.
  module ModuleLatticeKeyEncapsulation768
    ModuleLatticeKeyEncapsulation.define_parameter_set("ML-KEM-768", vector_length: 3, u_bit_count: 10, v_bit_count: 4)
  end

  # The common name of `ModuleLatticeKeyEncapsulation768`.
  alias MLKEM768 = ModuleLatticeKeyEncapsulation768
end
