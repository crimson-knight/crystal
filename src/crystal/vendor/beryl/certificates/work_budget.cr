require "./certificate"

module Crystal::Beryl::Certificates
  # :nodoc:
  #
  # The work one chain verification may cause, counted in units instead of
  # time, so a busy machine, a garbage collection or a move to another
  # thread cannot refuse a valid chain. A unit is about one nanosecond of a
  # release build on an Apple M4. Each charge covers the dearest input of
  # its kind, and is made before the work it covers.
  class WorkBudget
    # Raised when a charge passes the budget.
    class Spent < Exception
    end

    # Reading one byte of the presented certificates, and checking what it
    # says before the path search: names, extensions, name constraints.
    PRESENTED_BYTE_COST = 40_u64
    # One name of the leaf put into a set or looked up in one, and each of
    # its bytes.
    NAME_LOOKUP_COST      = 400_u64
    NAME_LOOKUP_BYTE_COST =  10_u64
    # One node of the path search, or one candidate issuer looked at.
    SEARCH_STEP_COST = 400_u64
    # Hashing or comparing one byte of a certificate.
    CERTIFICATE_BYTE_COST = 1_u64
    # Reading one name or one constraint for the name constraint checks, each
    # of its bytes, and each relative name of a directory name.
    NAME_READING_COST      = 400_u64
    NAME_READING_BYTE_COST =  25_u64
    RELATIVE_NAME_COST     = 400_u64
    # One certificate looked up under one issuer's constraints, and one of its
    # names looked at there.
    CONSTRAINT_PAIR_COST  = 100_u64
    CONSTRAINED_NAME_COST =  10_u64
    # One name compared with one constraint, 4 bytes of the constraint, and
    # one of its relative names.
    NAME_COMPARISON_COST             = 60_u64
    COMPARED_BYTE_COUNT_FOR_ONE_UNIT =  4_u32
    RELATIVE_NAME_COMPARISON_COST    = 20_u64
    # One name printed for a message.
    PRINTED_NAME_COST = 20_000_u64
    # Hashing one byte of a signed message.
    MESSAGE_BYTE_COST = 3_u64
    # One revocation list looked at for one certificate of a path.
    REVOCATION_LIST_STEP_COST = 50_u64
    # One entry of a revocation list checked again, and one searched for a
    # serial number.
    REVOCATION_ENTRY_COST  = 200_u64
    REVOCATION_LOOKUP_COST =   8_u64

    getter spent_unit_count : UInt64 = 0_u64

    def initialize(@largest_unit_count : UInt64)
    end

    # Takes *unit_count* units, or raises `Spent` when fewer are left.
    def charge(unit_count : UInt64) : Nil
      if unit_count > @largest_unit_count - @spent_unit_count
        raise Spent.new("#{@spent_unit_count} of #{@largest_unit_count} work units used, and the next step needs #{unit_count}")
      end
      @spent_unit_count += unit_count
    end

    def charge_presented_bytes(bytesize : UInt32) : Nil
      charge(bytesize.to_u64 * PRESENTED_BYTE_COST)
    end

    def charge_name_lookup(bytesize : UInt32) : Nil
      charge(NAME_LOOKUP_COST + bytesize.to_u64 * NAME_LOOKUP_BYTE_COST)
    end

    def charge_search_step(compared_bytesize : UInt32) : Nil
      charge(SEARCH_STEP_COST + compared_bytesize.to_u64 * CERTIFICATE_BYTE_COST)
    end

    def charge_name_reading(bytesize : UInt32, relative_name_count : UInt32) : Nil
      charge(NAME_READING_COST + bytesize.to_u64 * NAME_READING_BYTE_COST + relative_name_count.to_u64 * RELATIVE_NAME_COST)
    end

    def charge_name_comparison(constraint_bytesize : UInt32, relative_name_count : UInt32) : Nil
      charge(NAME_COMPARISON_COST + constraint_bytesize // COMPARED_BYTE_COUNT_FOR_ONE_UNIT + relative_name_count.to_u64 * RELATIVE_NAME_COMPARISON_COST)
    end

    def charge_signature_check(key : VerificationKey, message_bytesize : UInt32) : Nil
      charge(WorkBudget.signature_check_cost(key) + message_bytesize.to_u64 * MESSAGE_BYTE_COST)
    end

    # What one signature check under *key* costs, without hashing the message.
    def self.signature_check_cost(key : VerificationKey) : UInt64
      case key
      when Crypto::V1::RSA::PublicKey           then rsa_check_cost(key)
      when Crypto::V1::P256::PublicKey          then 80_000_u64
      when Crypto::V1::P384::PublicKey          then 250_000_u64
      when Crypto::V1::Ed25519::VerificationKey then 80_000_u64
      when Crypto::V1::MLDSA44::VerificationKey then 80_000_u64
      when Crypto::V1::MLDSA65::VerificationKey then 110_000_u64
      else                                           150_000_u64
      end
    end

    # One modular multiplication for each bit of the exponent and one more
    # for each bit that is set. Above 4,096 bits the slower multiplication runs.
    private def self.rsa_check_cost(key : Crypto::V1::RSA::PublicKey) : UInt64
      multiplication_count = (64 - key.public_exponent.leading_zeros_count + key.public_exponent.popcount).to_u64
      size = (key.modulus_bit_count.to_u64 + 1023) // 1024
      multiplication_cost = size > 4 ? 300_u64 * size * size : 150_u64 * size * size
      base_cost = size > 4 ? 250_000_u64 : 20_000_u64
      base_cost + multiplication_count * multiplication_cost
    end
  end
end
