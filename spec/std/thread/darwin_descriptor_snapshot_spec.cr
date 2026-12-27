# crystal: strict
require "../spec_helper"
require "../../support/darwin_descriptor_snapshot"

{% skip_file unless flag?(:darwin) %}

private alias Snapshot = DarwinDescriptorSnapshot
private alias NativeDescriptor = Snapshot::Native::Descriptor
private alias NativeSemaphore = Snapshot::Native::Semaphore
private alias WaitHandle = Snapshot::Handle

private def descriptor_list : Slice(NativeDescriptor)
  Slice(NativeDescriptor).new(257) do |slot|
    NativeDescriptor.new(number: slot, kind: Snapshot::PROX_FDTYPE_PIPE)
  end
end

private def wait_sample(name : String, status : UInt32 = Snapshot::PROC_FP_CLEXEC) : NativeSemaphore
  bytes = StaticArray(UInt8, 1024).new(0_u8)
  bytes.to_slice[0, name.bytesize].copy_from(name.to_slice)
  NativeSemaphore.new(status: status, name: bytes)
end

describe DarwinDescriptorSnapshot do
  describe ".process_id" do
    it "keeps the owned PID" do
      Snapshot.process_id(Process.pid.to_u32).should eq(Process.pid)
    end

    context "at the boundary of the signed system call" do
      it "accepts the first and last positive PID" do
        Snapshot.process_id(1_u32).should eq(1)
        Snapshot.process_id(2_147_483_647_u32).should eq(Int32::MAX)
      end
    end

    context "just past the boundary of a usable PID" do
      it "refuses absence and overflow before the system call" do
        {0_u32, 2_147_483_648_u32}.each do |pid|
          expect_raises(ArgumentError, "expected a positive Darwin PID") { Snapshot.process_id(pid) }
        end
      end
    end
  end

  it "distinguishes the test process directory from an unrelated one" do
    pid = Process.pid.to_u32
    Snapshot.owns_directory?(pid, Dir.current).should be_true
    Snapshot.owns_directory?(pid, File.dirname(Dir.current)).should be_false
  end

  describe ".decode" do
    it "uses only the complete rows the kernel returned" do
      entries = descriptor_list
      Snapshot.decode(entries, sizeof(NativeDescriptor)).should eq({0_u32 => Snapshot::PROX_FDTYPE_PIPE})
    end

    context "at the boundary of the handoff limit" do
      it "keeps all 256 descriptors, including the last one" do
        entries = descriptor_list
        entries[255] = NativeDescriptor.new(number: Int32::MAX, kind: Snapshot::PROX_FDTYPE_PSEM)
        captured = Snapshot.decode(entries, 256 * sizeof(NativeDescriptor))
        captured.size.should eq(256)
        captured[2_147_483_647_u32]?.should eq(Snapshot::PROX_FDTYPE_PSEM)
      end
    end

    context "just past the boundary of a complete list" do
      it "refuses the extra slot and missing, torn or oversized evidence" do
        entries = descriptor_list
        expect_raises(ArgumentError, "more than 256 Darwin descriptors") do
          Snapshot.decode(entries, entries.bytesize)
        end
        {-1, 0, sizeof(NativeDescriptor) - 1, sizeof(NativeDescriptor) + 1, entries.bytesize + 1}.each do |bytes|
          expect_raises(ArgumentError, "missing or partial Darwin descriptor list") { Snapshot.decode(entries, bytes) }
        end
      end

      it "refuses a repeated descriptor or a negative native number" do
        entries = descriptor_list
        entries[1] = entries[0]
        expect_raises(ArgumentError, "duplicate Darwin descriptor 0") { Snapshot.decode(entries, 2 * sizeof(NativeDescriptor)) }
        entries[1] = NativeDescriptor.new(number: -1, kind: Snapshot::PROX_FDTYPE_PIPE)
        expect_raises(ArgumentError, "negative Darwin descriptor") { Snapshot.decode(entries, 2 * sizeof(NativeDescriptor)) }
      end
    end
  end

  describe ".handle" do
    it "requires the actual close flag and retains the native descriptor and name" do
      name = "/CRYSTAL/31"
      Snapshot.handle(5_u32, wait_sample(name, 3_u32), sizeof(NativeSemaphore)).should eq(WaitHandle.new(5_u32, name))
    end

    context "at the boundary of a creator ID" do
      it "reads the complete name with the largest UInt64" do
        name = "/CRYSTAL/18446744073709551615"
        Snapshot.handle(3_u32, wait_sample(name), sizeof(NativeSemaphore)).name.should eq(name)
      end
    end

    context "just past the boundary of a private named handle" do
      it "fails on absent, short and oversized records, and a cleared flag" do
        sample = wait_sample("/CRYSTAL/1")
        {0, sizeof(NativeSemaphore) - 1, sizeof(NativeSemaphore) + 1}.each do |bytes|
          expect_raises(ArgumentError, "incomplete semaphore record at descriptor 3") { Snapshot.handle(3_u32, sample, bytes) }
        end
        expect_raises(ArgumentError, "semaphore 3 is missing close-on-exec") do
          Snapshot.handle(3_u32, wait_sample("/CRYSTAL/1", 1_u32), sizeof(NativeSemaphore))
        end
      end

      it "refuses malformed, missing, truncated and out-of-range names" do
        {"", "/other/1", "/CRYSTAL/", "/CRYSTAL/0", "/CRYSTAL/01", "/CRYSTAL/18446744073709551616"}.each do |name|
          expect_raises(ArgumentError, "invalid wait handle name at descriptor 3") do
            Snapshot.handle(3_u32, wait_sample(name), sizeof(NativeSemaphore))
          end
        end
        expect_raises(ArgumentError, "unterminated semaphore name at descriptor 3") do
          Snapshot.handle(3_u32, wait_sample("x" * 1024), sizeof(NativeSemaphore))
        end
      end
    end
  end

  describe ".checked_handles" do
    first = WaitHandle.new(3_u32, "/CRYSTAL/11")
    second = WaitHandle.new(5_u32, first.name)
    monitor = WaitHandle.new(8_u32, "/CRYSTAL/22")

    it "keeps two separate handles from one creator" do
      Snapshot.checked_handles([second, first]).should eq([first, second])
    end

    context "at the boundary of an additional worker" do
      it "keeps a held inventory intact when the third handle arrives and leaves" do
        held = Snapshot.checked_handles([second, first])
        current = Snapshot.checked_handles([second, monitor, first])
        current.should eq([first, second, monitor])
        held.should eq([first, second])
        Snapshot.checked_handles([first, second]).should eq(held)
      end
    end

    context "just past the boundary of a complete inventory" do
      it "rejects missing evidence, repeated slots, lost creator names and a fourth handle" do
        expect_raises(ArgumentError, "missing wait handles") { Snapshot.checked_handles([] of WaitHandle) }
        expect_raises(ArgumentError, "missing wait handles") { Snapshot.checked_handles([first]) }
        expect_raises(ArgumentError, "duplicate wait descriptor") { Snapshot.checked_handles([first, first]) }
        expect_raises(ArgumentError, "wrong wait handle creators") { Snapshot.checked_handles([first, monitor]) }
        extra = WaitHandle.new(9_u32, first.name)
        expect_raises(ArgumentError, "wrong wait handle creators") { Snapshot.checked_handles([first, second, extra]) }
        expect_raises(ArgumentError, "too many wait handles") { Snapshot.checked_handles([first, second, monitor, extra]) }
      end
    end
  end
end
