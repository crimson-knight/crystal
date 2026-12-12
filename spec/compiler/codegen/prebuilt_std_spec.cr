require "../../spec_helper"

private alias StdBundle = Crystal::PrebuiltStd

private def std_key : StdBundle::Key
  StdBundle::Key.new("1" * 40, "2" * 64, "aarch64-apple-macosx27.2", "3" * 64, "21.1.8")
end

private def std_unit : StdBundle::Unit
  StdBundle::Unit.new("utf8", "4" * 64, Crystal::Digest::SHA256.hexdigest("object"), Base64.strict_encode("object"),
    [Base64.strict_encode("reference")], [Base64.strict_encode("export")])
end

private def std_manifest : StdBundle::Manifest
  StdBundle::Manifest.new(1, std_key, [std_unit])
end

private def verify_std(raw : String, key = std_key) : StdBundle::Manifest
  StdBundle::Manifest.verify(raw, Crystal::Digest::SHA256.hexdigest(raw), key)
end

private def std_walk(type : Crystal::Type, blocker : String? = nil) : Crystal::IrSkip::Walk
  digest = Crystal::IrSkip::Digest.new(0_u64, 0_u64)
  Crystal::IrSkip::Walk.new(digest, digest, digest, blocker, [type] of Crystal::Type,
    [] of {Crystal::Def, Crystal::Type}, [] of Crystal::Const, [] of Crystal::MetaTypeVar)
end

describe Crystal::PrebuiltStd::Key do
  describe "#verify" do
    it "accepts a full commit and rejects a shortened or missing one" do
      std_key.verify(std_key)
      {"1" * 39, ""}.each do |commit|
        short = std_key.copy_with(compiler_commit: commit)
        expect_raises(StdBundle::Refusal, "compiler commit mismatch") { short.verify(short) }
      end
    end

    it "requires every field even under a new trusted manifest digest" do
      {
        {std_key.copy_with(compiler_commit: "a" * 40), "compiler commit"},
        {std_key.copy_with(compiler_sha256: "b" * 64), "compiler SHA256"},
        {std_key.copy_with(target_triple: "aarch64-unknown-linux-gnu"), "target triple"},
        {std_key.copy_with(flags_sha256: "c" * 64), "flags"},
        {std_key.copy_with(llvm_version: "21.1.9"), "LLVM version"},
      }.each do |key, field|
        expect_raises(StdBundle::Refusal, "#{field} mismatch") { verify_std(std_manifest.copy_with(key: key).to_json) }
      end
    end
  end
end

describe Crystal::PrebuiltStd::Manifest do
  describe ".verify" do
    it "requires a separate digest before decoding anything" do
      raw = std_manifest.to_json
      verify_std(raw).should eq(std_manifest)
      expect_raises(StdBundle::Refusal, "missing manifest") { StdBundle::Manifest.verify(raw, nil, std_key) }
      expect_raises(StdBundle::Refusal, "SHA256 mismatch") { StdBundle::Manifest.verify("{", "0" * 64, std_key) }
      expect_raises(StdBundle::Refusal, "malformed manifest") { verify_std(%({})) }
      expect_raises(StdBundle::Refusal, "format") { verify_std(std_manifest.copy_with(format_version: 2).to_json) }
    end

    it "rejects duplicate, foreign, missing and damaged objects even with a valid outer pin" do
      {[] of StdBundle::Unit, [std_unit, std_unit], [std_unit.copy_with(label: "app")]}.each do |entries|
        expect_raises(StdBundle::Refusal, "roster") { verify_std(std_manifest.copy_with(list_of_units: entries).to_json) }
      end
      {"", Base64.strict_encode("objecT")}.each do |payload|
        unit = std_unit.copy_with(payload: payload)
        expect_raises(StdBundle::Refusal, "object SHA256") { verify_std(std_manifest.copy_with(list_of_units: [unit]).to_json) }
      end
    end
  end
end

describe Crystal::PrebuiltStd do
  describe ".read_file" do
    it "accepts the last allowed byte and refuses one more, empty, missing and linked inputs" do
      with_tempfile("std-size", "std-link") do |path, link|
        expect_raises(File::Error) { StdBundle.read_file(path) }
        File.write(path, "")
        expect_raises(StdBundle::Refusal, "size") { StdBundle.read_file(path) }
        File.write(path, "a" * StdBundle::LIMIT)
        StdBundle.read_file(path).bytesize.should eq(StdBundle::LIMIT)
        File.symlink(path, link)
        expect_raises(StdBundle::Refusal, "regular file") { StdBundle.read_file(link) }
        File.open(path, "a") { |file| file << "b" }
        expect_raises(StdBundle::Refusal, "size") { StdBundle.read_file(path) }
      end
    end
  end
end

describe Crystal::PrebuiltStd::Plan do
  describe "#export" do
    it "round trips a unit through disk and the object stage and preserves the published directory" do
      with_tempfile("std-publish") do |directory|
        errors = IO::Memory.new
        publisher = StdBundle::Plan.new(directory, std_key)
        publisher.export([std_unit], errors)
        raw = File.read(File.join(directory, "manifest.json"))
        pin = Crystal::Digest::SHA256.hexdigest(raw)
        errors.to_s.should contain(pin)
        expect_raises(File::Error) { publisher.export([std_unit], errors) }
        recipient = StdBundle::Plan.new(nil, std_key)
        recipient.list_of_labels << "utf8"
        recipient.load(directory, pin, std_key, errors)
        StdBundle::Plan.from_json(recipient.to_json).list_of_units.should eq([std_unit])
      end
    end
  end
end

describe Crystal::PrebuiltStd::Dependencies do
  describe "#label_for" do
    it "requires a std definition and an exact owner" do
      analysis = StdBundle::Dependencies.new("/std/")
      signature = "*Crystal::Mica::Core::UTF8::valid_from?<Pointer(UInt8), Int32, Int32>:Bool"
      location = Crystal::Location.new("/std/crystal/mica/core/utf8.cr", 1, 1)
      analysis.label_for(signature, location).should eq("utf8")
      analysis.label_for(signature, nil).should be_nil
      analysis.label_for(signature, Crystal::Location.new("/std2/crystal/mica/core/utf8.cr", 1, 1)).should be_nil
      analysis.label_for(signature.sub("UTF8", "UTF8Extra"), location).should be_nil
    end
  end

  describe "#declaration" do
    it "resolves a reopening in either declaration order and rebuilds only the affected unit" do
      program = Crystal::Program.new
      std = Crystal::Location.new("/std/string.cr", 1, 1)
      local = Crystal::Location.new("/project/lib/ext.cr", 1, 1)
      { {std, local}, {local, std} }.each do |first, second|
        analysis = StdBundle::Dependencies.new("/std/")
        analysis.declaration(program.string, first)
        analysis.declaration(program.string.metaclass, second)
        analysis.record_walk("utf8", std_walk(program.string))
        analysis.record_walk("sha1", std_walk(program.int32))
        plan = StdBundle::Plan.new(nil, std_key)
        errors = IO::Memory.new
        analysis.select_units(plan, errors)
        plan.list_of_labels.should eq(["sha1"])
        errors.to_s.should contain("reopened or overridden String")
      end
    end
  end

  describe "#record_walk" do
    it "refuses incomplete evidence for any function in a unit" do
      analysis = StdBundle::Dependencies.new("/std/")
      program = Crystal::Program.new
      analysis.record_walk("utf8", std_walk(program.string, "unknown node"))
      analysis.record_walk("utf8", std_walk(program.int32))
      plan = StdBundle::Plan.new(nil, std_key)
      errors = IO::Memory.new
      analysis.select_units(plan, errors)
      plan.list_of_labels.should be_empty
      errors.to_s.should contain("unknown node")
    end
  end

  describe "#select_units" do
    it "keeps a complete unit with standard-only reopenings and declines absent units" do
      analysis = StdBundle::Dependencies.new("/std/")
      program = Crystal::Program.new
      analysis.declaration(program.string, Crystal::Location.new("/std/string.cr", 1, 1))
      analysis.declaration(program.string, Crystal::Location.new("/std/string/extensions.cr", 1, 1))
      analysis.record_walk("utf8", std_walk(program.string))
      plan = StdBundle::Plan.new(nil, std_key)
      analysis.select_units(plan, IO::Memory.new)
      plan.list_of_labels.should eq(["utf8"])
    end
  end
end
