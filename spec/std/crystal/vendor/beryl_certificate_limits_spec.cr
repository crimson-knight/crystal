require "../../spec_helper"
require "../../../../src/crystal/vendor/beryl"
require "file_utils"

# What Beryl 0.2.14 changed in certificate handling, through the fork's
# `Crystal::Beryl`: verification counts its work instead of its time, names
# from a peer are printed on one line, and PEM and trust directories are read
# within limits.

private alias Certificates = Crystal::Beryl::Certificates
private alias Verification = Certificates::ChainVerification
private alias PEM = Crystal::Beryl::Encoding::PEM

private def certificate_from_fixture(file : String) : Certificates::Certificate
  Certificates::Certificate.list_from_pem(File.read(datapath("beryl_client_certificates", file))).first
end

private def verify_within(largest_work_unit_count : UInt64) : Array(Certificates::Certificate)
  leaf = certificate_from_fixture("server.pem")
  store = Certificates::TrustStore.new([certificate_from_fixture("ca.pem")])
  limits = Verification::Limits.new(largest_work_unit_count: largest_work_unit_count)
  Verification.new(store, limits: limits).verify(leaf, time: leaf.not_before + 60_u8.seconds)
end

private def verified_within?(largest_work_unit_count : UInt64) : Bool
  verify_within(largest_work_unit_count)
  true
rescue error : Certificates::VerificationFailed
  error.reason.should eq Certificates::FailureReason::BudgetExceeded
  false
end

# The smallest budget that the fixture chain passes with.
private def smallest_sufficient_work_unit_count : UInt64
  Range.new(0_u64, 50_000_000_u64).bsearch { |count| verified_within?(count) } || raise "the default budget is too small"
end

private def der_element(tag : UInt8, content : Bytes) : Bytes
  io = IO::Memory.new
  io.write_byte(tag)
  if content.size < 128
    io.write_byte(content.size.to_u8)
  else
    io.write_byte(0x82_u8)
    io.write_bytes(content.size.to_u16, IO::ByteFormat::BigEndian)
  end
  io.write(content)
  io.to_slice
end

# A name whose one attribute is the common name *value*.
private def common_name(value : String) : Certificates::DistinguishedName
  attribute_type = Bytes[0x06, 0x03, 0x55, 0x04, 0x03]
  attribute = der_element(0x30_u8, attribute_type + der_element(0x0c_u8, value.to_slice))
  encoded = der_element(0x30_u8, der_element(0x31_u8, attribute))
  Certificates::DistinguishedName.read(Crystal::Beryl::Encoding::DER::Reader.new(encoded))
end

private def with_trust_directory(& : Path ->) : Nil
  directory = Path[File.tempname("crystal-beryl-trust")]
  Dir.mkdir(directory)
  begin
    yield directory
  ensure
    FileUtils.rm_rf(directory.to_s)
  end
end

describe Verification do
  describe "#verify" do
    it "limits the work by default, and not the time" do
      limits = Verification::Limits.new
      limits.largest_work_unit_count.should eq 50_000_000_u64
      limits.largest_elapsed_time.should eq Time::Span::MAX
    end

    it "accepts a chain by default when an hour passes between two looks at the clock" do
      leaf = certificate_from_fixture("server.pem")
      anchor = certificate_from_fixture("ca.pem")
      now = Time::Instant.new(42_i64, 0)
      clock = -> { now += 1_u8.hour }
      verifier = Verification.new(Certificates::TrustStore.new([anchor]), instant_source: clock)
      verifier.verify(leaf, time: leaf.not_before + 60_u8.seconds).should eq [leaf, anchor]
    end

    context "at the boundary of the work allowed" do
      it "accepts the chain with exactly the work it needs, each time" do
        count = smallest_sufficient_work_unit_count
        5.times { verify_within(count).size.should eq 2 }
      end
    end

    context "just past the boundary of the work allowed" do
      it "refuses the chain with one unit less, each time" do
        count = smallest_sufficient_work_unit_count - 1_u64
        5.times do
          error = expect_raises(Certificates::VerificationFailed) { verify_within(count) }
          error.reason.should eq Certificates::FailureReason::BudgetExceeded
        end
      end

      it "refuses the chain with no work allowed" do
        verified_within?(0_u64).should be_false
      end
    end
  end
end

describe Certificates::DistinguishedName do
  describe "#to_s" do
    it "prints a line break, a terminal code and a separator so that the name stays on one line" do
      common_name("a\nb").to_s.should eq "CN=a\\0Ab"
      common_name("\e[31mred").to_s.should eq "CN=\\1B[31mred"
      common_name("a, O=b").to_s.should eq "CN=a\\, O\\=b"
    end

    context "at the boundary: 512 printed bytes" do
      it "prints the whole name" do
        common_name("a" * 509).to_s.should eq "CN=#{"a" * 509}"
      end
    end

    context "just past the boundary: 513 printed bytes" do
      it "cuts the name and marks the cut" do
        name = common_name("a" * 510)
        name.to_s.should eq "CN=#{"a" * 509}... (cut, #{name.encoded.size} bytes)"
      end
    end
  end

  describe "#inspect" do
    it "prints the name the same way" do
      common_name("a\nb").inspect.should contain "CN=a\\0Ab"
    end
  end
end

describe PEM do
  describe ".decode_blocks" do
    it "decodes an empty body to no bytes" do
      PEM.decode_blocks("-----BEGIN A-----\n-----END A-----\n").should eq [PEM::Block.new("A", Bytes.empty)]
    end

    it "refuses padding inside a group" do
      expect_raises(Crystal::Beryl::Encoding::MalformedEncoding) do
        PEM.decode_blocks("-----BEGIN A-----\nAA=A\n-----END A-----\n")
      end
    end
  end
end

describe Certificates::TrustStore do
  describe ".from_directory" do
    it "loads the entries with a hashed name and leaves the other files" do
      with_trust_directory do |directory|
        File.copy(datapath("beryl_client_certificates", "ca.pem"), directory / "5ad8a5d6.0")
        File.copy(datapath("beryl_client_certificates", "server.pem"), directory / "server.pem")
        store = Certificates::TrustStore.from_directory(directory.to_s)
        store.list_of_certificates.should eq [certificate_from_fixture("ca.pem")]
      end
    end

    context "at the boundary: as many entries as allowed" do
      it "loads them" do
        with_trust_directory do |directory|
          File.copy(datapath("beryl_client_certificates", "ca.pem"), directory / "00000001.0")
          store = Certificates::TrustStore.from_directory(directory.to_s, largest_file_count: 1_u16)
          store.list_of_certificates.size.should eq 1
        end
      end
    end

    context "just past the boundary: one entry too many" do
      it "refuses the directory" do
        with_trust_directory do |directory|
          File.copy(datapath("beryl_client_certificates", "ca.pem"), directory / "00000001.0")
          File.copy(datapath("beryl_client_certificates", "server.pem"), directory / "00000002.0")
          expect_raises(Certificates::Error) do
            Certificates::TrustStore.from_directory(directory.to_s, largest_file_count: 1_u16)
          end
        end
      end
    end
  end
end
