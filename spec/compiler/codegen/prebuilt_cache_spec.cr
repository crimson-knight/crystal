require "../../spec_helper"

private def with_release_prebuilt_cache(with_stable_numbering : Bool = true, & : Crystal::PrebuiltCache ->) : Nil
  with_tempdir do
    Dir.mkdir("local")
    Dir.mkdir("recipient")
    File.write("local/bc_flags.o3", "settings")
    2.times do |index|
      stem = "local/_main.o3.p#{index}of2"
      File.write("#{stem}.o", "object#{index}")
      Crystal::PartitionObjectRecord.write("#{stem}.partition", "hash#{index}", ["used"], ["exported"], "#{stem}.o")
    end
    if with_stable_numbering
      numbering = Crystal::StableNumbering.new
      numbering.type_ids_by_stable_key["String"] = 1
      numbering.save("local")
    end
    key = Crystal::PrebuiltCache::Key.new("1.22.3", "a" * 64, "b" * 64, "aarch64-apple-macosx26.5", "c" * 64, "d" * 40, "21.1.8")
    cache = Crystal::PrebuiltCache.new(key, 2, "settings", Crystal::PrebuiltCache::MODE_RELEASE_PARTITIONS, "bc_flags.o3", ".o")
    cache.export("local", "bundle")
    yield cache
  end
end

private def with_multi_module_prebuilt_cache(& : Crystal::PrebuiltCache ->) : Nil
  with_tempdir do
    Dir.mkdir("local")
    Dir.mkdir("recipient")
    File.write("local/bc_flags.o3", "mm-settings")
    File.write("local/ignored_unit.bc", "bitcode-that-must-not-be-exported")
    File.write("local/incremental_cache.json", "{}")
    numbering = Crystal::StableNumbering.new
    numbering.type_ids_by_stable_key["String"] = 1
    numbering.save("local")

    manifest = Crystal::IrSkip::Manifest.new("salt-value")
    manifest.save("local")

    {"Framework.o3", "Stdlib.o3"}.each_with_index do |stem, index|
      object_path = "local/#{stem}.o"
      hash_path = "local/#{stem}.hash"
      File.write(object_path, "mm-object-#{index}")
      stamp = Crystal::CachedObjectRecord::FileStamp.of?(object_path)
      raise "missing stamp" unless stamp
      record = Crystal::CachedObjectRecord.new("modhash#{index}", [stamp])
      File.write(hash_path, record.to_json)
    end

    key = Crystal::PrebuiltCache::Key.new("1.22.3", "a" * 64, "b" * 64, "aarch64-apple-macosx26.5", "c" * 64, "d" * 40, "21.1.8")
    cache = Crystal::PrebuiltCache.new(key, 1, "mm-settings", Crystal::PrebuiltCache::MODE_MULTI_MODULE, "bc_flags.o3", ".o")
    cache.export("local", "bundle", %w(Framework.o3.o Stdlib.o3.o))
    yield cache
  end
end

private def prebuilt_pin : String
  Crystal::PrebuiltCache.sha256("bundle/manifest.json")
end

private def refuse_prebuilt(cache : Crystal::PrebuiltCache, reason : String) : Nil
  expect_raises(Crystal::PrebuiltCache::Refusal, reason) { cache.seed("bundle", "recipient", prebuilt_pin) }
  Dir.empty?("recipient").should be_true
  Dir.children(".").sort.should eq(%w(bundle local recipient))
end

describe Crystal::PrebuiltCache do
  describe "publisher pin and bounds" do
    it "checks both the single-file and remaining bundle limits before copying" do
      limit = Crystal::PrebuiltCache::MAX_FILE_BYTES.to_i64
      remaining = Crystal::PrebuiltCache::MAX_BUNDLE_BYTES.to_i64
      Crystal::PrebuiltCache.check_size("a", limit, remaining)
      Crystal::PrebuiltCache.check_size("a", limit, limit)
      expect_raises(Crystal::PrebuiltCache::Refusal, "oversized file: a") { Crystal::PrebuiltCache.check_size("a", limit + 1, remaining) }
      expect_raises(Crystal::PrebuiltCache::Refusal, "oversized bundle") { Crystal::PrebuiltCache.check_size("a", limit, limit - 1) }
      expect_raises(Crystal::PrebuiltCache::Refusal, "empty file: a") { Crystal::PrebuiltCache.check_size("a", 0_i64, remaining) }
    end

    it "rejects one release partition and counts too large for any manifest" do
      with_release_prebuilt_cache do |cache|
        expect_raises(Crystal::PrebuiltCache::Refusal, "at least two release partitions") do
          Crystal::PrebuiltCache.new(cache.key, 1, "settings")
        end
        expect_raises(Crystal::PrebuiltCache::Refusal, "oversized manifest") do
          Crystal::PrebuiltCache.new(cache.key, Int32::MAX, "settings").export("local", "huge")
        end
        File.exists?("huge").should be_false
      end
    end

    it "guards writable roots, siblings and indirect aliases before creating files" do
      with_release_prebuilt_cache do
        Crystal::PrebuiltCache.check_read_only_root("bundle", "bundle-other", "app", nil)
        {"bundle", "bundle/new/cache", "."}.each do |path|
          expect_raises(Crystal::PrebuiltCache::Refusal, "overlaps") do
            Crystal::PrebuiltCache.check_read_only_root("bundle", path, "app", nil)
          end
        end
        {% unless flag?(:win32) %}
          File.symlink("bundle", "alias")
          expect_raises(Crystal::PrebuiltCache::Refusal, "overlaps") do
            Crystal::PrebuiltCache.check_read_only_root("bundle", "local", "alias/app", nil)
          end
        {% end %}
        File.exists?("bundle/new").should be_false
      end
    end

    {% unless flag?(:win32) %}
      it "resolves the actual parent through a symlink before processing dot-dot" do
        with_release_prebuilt_cache do
          Dir.mkdir("bundle/nested")
          File.symlink("bundle/nested", "alias")
          Crystal::PrebuiltCache.check_read_only_root("bundle", "local", "app", "sibling")
          expect_raises(Crystal::PrebuiltCache::Refusal, "overlaps") do
            Crystal::PrebuiltCache.check_read_only_root("bundle", "local", "app", "alias/../new")
          end
          File.exists?("bundle/new").should be_false
        end
      end

      it "refuses a filesystem root containing the output or the shipped cache" do
        with_release_prebuilt_cache do
          expect_raises(Crystal::PrebuiltCache::Refusal, "overlaps") do
            Crystal::PrebuiltCache.check_read_only_root("/", nil, "app", nil)
          end
          expect_raises(Crystal::PrebuiltCache::Refusal, "overlaps") do
            Crystal::PrebuiltCache.check_read_only_root("bundle", "/", "app", nil)
          end
        end
      end

      it "checks the physical parent of a new export against the output" do
        with_release_prebuilt_cache do
          Dir.mkdir("local/nested")
          File.symlink("local/nested", "alias")
          Crystal::PrebuiltCache.check_export_destination("alias/../other", "local/app")
          expect_raises(Crystal::PrebuiltCache::Refusal, "destination is the build output") do
            Crystal::PrebuiltCache.check_export_destination("alias/../app", "local/app")
          end
        end
      end
    {% end %}

    it "accepts a new export destination and refuses empty, existing, orphaned or output paths" do
      with_release_prebuilt_cache do
        Crystal::PrebuiltCache.check_export_destination("fresh", "app")
        Crystal::PrebuiltCache.check_export_destination("local/fresh", "app")
        expect_raises(Crystal::PrebuiltCache::Refusal, "empty destination") do
          Crystal::PrebuiltCache.check_export_destination("", "app")
        end
        {"bundle", "local", "local/bc_flags.o3", "."}.each do |path|
          expect_raises(Crystal::PrebuiltCache::Refusal, "destination already exists") do
            Crystal::PrebuiltCache.check_export_destination(path, "app")
          end
        end
        {"missing/fresh", "local/bc_flags.o3/fresh", "missing/../fresh"}.each do |path|
          expect_raises(Crystal::PrebuiltCache::Refusal, "destination parent is not a directory") do
            Crystal::PrebuiltCache.check_export_destination(path, "app")
          end
        end
        expect_raises(Crystal::PrebuiltCache::Refusal, "destination is the build output") do
          Crystal::PrebuiltCache.check_export_destination("app", "app")
        end
        expect_raises(Crystal::PrebuiltCache::Refusal, "destination is the build output") do
          Crystal::PrebuiltCache.check_export_destination("local/../app", File.expand_path("app"))
        end
        Dir.children(".").sort.should eq(%w(bundle local recipient))
      end
    end

    it "refuses a replacement object even when the supplier updates its manifest hash" do
      with_release_prebuilt_cache do |cache|
        original = prebuilt_pin
        path = "bundle/_main.o3.p1of2.o"
        old_hash = Crystal::PrebuiltCache.sha256(path)
        File.write(path, "object9")
        manifest = "bundle/manifest.json"
        File.write(manifest, File.read(manifest).sub(old_hash, Crystal::PrebuiltCache.sha256(path)))
        prebuilt_pin.should_not eq(original)
        expect_raises(Crystal::PrebuiltCache::Refusal, "manifest SHA256 mismatch") { cache.seed("bundle", "recipient", original) }
        Dir.empty?("recipient").should be_true
        Dir.children(".").sort.should eq(%w(bundle local recipient))
      end
    end

    it "requires exactly 64 lowercase hexadecimal digits from the caller" do
      with_release_prebuilt_cache do |cache|
        {nil, "", "a" * 63, "a" * 65, "X" * 64, prebuilt_pin + "\n"}.each do |pin|
          expect_raises(Crystal::PrebuiltCache::Refusal, "expected a trusted manifest SHA256") { cache.seed("bundle", "recipient", pin) }
          Dir.empty?("recipient").should be_true
        end
        cache.seed("bundle", "recipient", prebuilt_pin).should eq(2)
      end
    end

    it "exports and imports exactly MAX_MANIFEST_BYTES and rejects one more byte in both directions" do
      with_release_prebuilt_cache do |cache|
        limit = Crystal::PrebuiltCache::MAX_MANIFEST_BYTES
        key = cache.key
        padding = limit - File.size("bundle/manifest.json").to_i
        {0, 1}.each do |extra|
          padded = Crystal::PrebuiltCache::Key.new(key.compiler_version + "x" * (padding + extra),
            key.compiler_sha256, key.flags_sha256, key.target_triple, key.shard_lock_sha256, key.compiler_commit, key.llvm_version)
          candidate = Crystal::PrebuiltCache.new(padded, 2, "settings")
          if extra == 0
            candidate.export("local", "exact")
            File.size("exact/manifest.json").should eq(limit)
            candidate.seed("exact", "recipient", Crystal::PrebuiltCache.sha256("exact/manifest.json")).should eq(2)
          else
            expect_raises(Crystal::PrebuiltCache::Refusal, "oversized manifest") { candidate.export("local", "oversized") }
            File.exists?("oversized").should be_false
            Dir.mkdir("empty")
            File.write("exact/manifest.json", File.read("exact/manifest.json").sub("1.22.3", "1.22.3x"))
            File.size("exact/manifest.json").should eq(limit + 1)
            expect_raises(Crystal::PrebuiltCache::Refusal, "oversized manifest") do
              candidate.seed("exact", "empty", Crystal::PrebuiltCache.sha256("exact/manifest.json"))
            end
            Dir.empty?("empty").should be_true
            Dir.glob(".prebuilt-*").should be_empty
          end
        end
      end
    end

    it "refuses an empty manifest, malformed JSON and invalid UTF-8 before publication" do
      with_release_prebuilt_cache do |cache|
        path = "bundle/manifest.json"
        File.write(path, "")
        refuse_prebuilt(cache, "empty manifest")
        File.write(path, "{")
        expect_raises(JSON::ParseException, "Unexpected token: <EOF>") { cache.seed("bundle", "recipient", prebuilt_pin) }
        Dir.empty?("recipient").should be_true
        File.write(path, Bytes[0xff])
        refuse_prebuilt(cache, "invalid manifest encoding")
      end
    end

    it "refuses an empty object and a missing object separately" do
      with_release_prebuilt_cache do |cache|
        path = "bundle/_main.o3.p0of2.o"
        File.write(path, "")
        refuse_prebuilt(cache, "empty file: _main.o3.p0of2.o")
        File.delete(path)
        refuse_prebuilt(cache, "cache roster mismatch")
      end
    end

    it "rejects a forged length in authenticated IR metadata before allocation" do
      with_multi_module_prebuilt_cache do |cache|
        path = "bundle/#{Crystal::IrSkip::FILENAME}"
        old_hash = Crystal::PrebuiltCache.sha256(path)
        File.write(path, Bytes[0xff, 0xff, 0xff, 0x7f])
        manifest = "bundle/manifest.json"
        File.write(manifest, File.read(manifest).sub(old_hash, Crystal::PrebuiltCache.sha256(path)))
        refuse_prebuilt(cache, "invalid ir_skip_manifest.bin")
      end
    end

    it "accepts one pair of one-byte payload and record, excluding unlinked modules" do
      with_multi_module_prebuilt_cache do |cache|
        File.write("local/Framework.o3.o", "x")
        stamp = Crystal::CachedObjectRecord::FileStamp.of?("local/Framework.o3.o") || raise "missing stamp"
        File.write("local/Framework.o3.hash", Crystal::CachedObjectRecord.new("module", [stamp]).to_json)
        digest = cache.export("local", "one", ["Framework.o3.o"])
        digest.should eq(Crystal::PrebuiltCache.sha256("one/manifest.json"))
        cache.seed("one", "recipient", Crystal::PrebuiltCache.sha256("one/manifest.json")).should eq(1)
        File.read("recipient/Framework.o3.o").should eq("x")
        Dir.glob("one/Stdlib*").should be_empty
      end
    end

    it "rejects zero pairs on export and import and a stale linked object" do
      with_multi_module_prebuilt_cache do |cache|
        expect_raises(Crystal::PrebuiltCache::Refusal, "no cached object modules") { cache.export("local", "zero", [] of String) }
        File.write("local/Framework.o3.o", "changed")
        expect_raises(Crystal::PrebuiltCache::Refusal, "missing or stale cached object Framework") do
          cache.export("local", "stale", ["Framework.o3.o"])
        end
        path = "bundle/manifest.json"
        manifest = Crystal::PrebuiltCache::Manifest.from_json(File.read(path))
        manifest.list_of_files.pop(4).each { |entry| File.delete("bundle/#{entry.filename}") }
        File.write(path, manifest.to_json)
        refuse_prebuilt(cache, "module roster mismatch")
      end
    end
  end

  describe "release partition symbols" do
    it "round trips raw LLVM symbol bytes through export, seed and stamp rebinding" do
      with_release_prebuilt_cache do |cache|
        stem = "_main.o3.p0of2"
        names = ["plain", "\u0001l__crystal_private.'\\xFF'", "\u0001l__crystal_private.'\xFF'", "\x80", "replacement-\uFFFD"]
        Crystal::PartitionObjectRecord.write("local/#{stem}.partition", "hash0", names, names, "local/#{stem}.o")
        pin = cache.export("local", "binary")
        cache.seed("binary", "recipient", pin).should eq(2)
        record = Crystal::PartitionObjectRecord.read?("recipient/#{stem}.partition") || raise "missing partition record"
        record.list_of_referenced_names.should eq(names)
        record.list_of_exports.should eq(names)
        record.describes?("hash0", "recipient/#{stem}.o").should be_true
      end
    end

    it "refuses malformed encoded symbols and old lossy records" do
      with_release_prebuilt_cache do
        path = "local/_main.o3.p0of2.partition"
        original = File.read(path)
        {"\0", "\0f", "\0zz", "\uFFFD"}.each do |broken|
          File.write(path, original.sub(%("used"), broken.to_json))
          Crystal::PartitionObjectRecord.read?(path).should be_nil
        end
      end
    end
  end

  describe "release_partitions mode" do
    it "seeds partition objects and stable_numbering.json and rebinds their stamps" do
      with_release_prebuilt_cache do |cache|
        seeded = cache.seed("bundle", "recipient", prebuilt_pin)
        seeded.should eq(2)
        File.read("recipient/bc_flags.o3").should eq("settings")
        File.file?("recipient/#{Crystal::PrebuiltCache::PORTABLE_PATHS_MARKER}").should be_true
        loaded_numbering = Crystal::StableNumbering.load("recipient")
        loaded_numbering.type_ids_by_stable_key["String"]?.should eq(1)
        2.times do |index|
          stem = "recipient/_main.o3.p#{index}of2"
          record = Crystal::PartitionObjectRecord.from_json(File.read("#{stem}.partition"))
          record.describes?("hash#{index}", "#{stem}.o").should be_true
          record.describes?("different", "#{stem}.o").should be_false
          record.list_of_exports.should eq(["exported"])
          record.list_of_referenced_names.should eq(["used"])
          File.read("#{stem}.o").should eq("object#{index}")
        end
      end
    end

    it "also seeds non-incremental release partition bundles without stable_numbering.json" do
      with_release_prebuilt_cache(with_stable_numbering: false) do |cache|
        seeded = cache.seed("bundle", "recipient", prebuilt_pin)
        seeded.should eq(2)
        File.exists?("recipient/#{Crystal::StableNumbering::FILENAME}").should be_false
        2.times do |index|
          stem = "recipient/_main.o3.p#{index}of2"
          record = Crystal::PartitionObjectRecord.from_json(File.read("#{stem}.partition"))
          record.describes?("hash#{index}", "#{stem}.o").should be_true
        end
      end
    end

    {
      {"compiler_version", "compiler version"},
      {"compiler_commit", "compiler commit"},
      {"llvm_version", "LLVM version"},
      {"compiler_sha256", "compiler SHA256"},
      {"flags_sha256", "flags"},
      {"target_triple", "target triple"},
      {"shard_lock_sha256", "shard.lock"},
    }.each do |field, label|
      it "refuses a changed #{field}" do
        with_release_prebuilt_cache do |cache|
          path = "bundle/manifest.json"
          prefix = %("#{field}":")
          File.write(path, File.read(path).sub(prefix, "#{prefix}x"))
          refuse_prebuilt(cache, "#{label} mismatch")
        end
      end

      it "refuses a missing #{field}" do
        with_release_prebuilt_cache do |cache|
          path = "bundle/manifest.json"
          File.write(path, File.read(path).sub(/"#{field}":"[^"]*",?/, "").sub(",}", "}"))
          expect_raises(JSON::ParseException, field) { cache.seed("bundle", "recipient", prebuilt_pin) }
          Dir.empty?("recipient").should be_true
        end
      end
    end

    it "rejects one changed object byte with identical file size" do
      with_release_prebuilt_cache do |cache|
        File.write("bundle/_main.o3.p1of2.o", "object0")
        refuse_prebuilt(cache, "SHA256 mismatch for _main.o3.p1of2.o")
      end
    end

    it "verifies every file hash before parsing any partition record" do
      with_release_prebuilt_cache do |cache|
        path = "bundle/_main.o3.p1of2.partition"
        File.write(path, File.read(path).sub("hash1", "hash2"))
        refuse_prebuilt(cache, "SHA256 mismatch for _main.o3.p1of2.partition")
      end
    end

    it "rejects one changed byte in stable_numbering.json" do
      with_release_prebuilt_cache do |cache|
        path = "bundle/#{Crystal::StableNumbering::FILENAME}"
        File.write(path, File.read(path).sub("String", "Strinh"))
        refuse_prebuilt(cache, "SHA256 mismatch for #{Crystal::StableNumbering::FILENAME}")
      end
    end

    it "refuses a missing manifest" do
      with_release_prebuilt_cache do |cache|
        File.delete("bundle/manifest.json")
        expect_raises(File::Error, "manifest.json") { cache.seed("bundle", "recipient", "a" * 64) }
        Dir.empty?("recipient").should be_true
      end
    end

    it "refuses an oversized manifest one byte above MAX_MANIFEST_BYTES" do
      with_release_prebuilt_cache do |cache|
        File.write("bundle/manifest.json", "x" * (Crystal::PrebuiltCache::MAX_MANIFEST_BYTES + 1))
        refuse_prebuilt(cache, "oversized manifest")
      end
    end

    it "refuses a foreign file or a missing pair member" do
      with_release_prebuilt_cache do |cache|
        File.write("bundle/infer_program.bin", "snapshot")
        refuse_prebuilt(cache, "roster mismatch")
        File.delete("bundle/infer_program.bin")
        File.delete("bundle/_main.o3.p0of2.o")
        refuse_prebuilt(cache, "roster mismatch")
      end
    end

    it "refuses traversal paths, duplicate entries, wrong format_version, wrong mode, and duplicate JSON keys" do
      with_release_prebuilt_cache do |cache|
        path = "bundle/manifest.json"
        encoded = File.read(path)
        ["../outside", "_main.o3.p0of2.o"].each do |replacement|
          File.write(path, encoded.sub("_main.o3.p1of2.o", replacement))
          refuse_prebuilt(cache, "roster mismatch")
        end
        File.write(path, encoded.sub(%("format_version":2), %("format_version":3)))
        refuse_prebuilt(cache, "format version mismatch")
        File.write(path, encoded.sub(%("mode":"release_partitions"), %("mode":"multi_module")))
        refuse_prebuilt(cache, "cache mode mismatch")
        File.write(path, encoded.sub("{", %({"format_version":2,)))
        refuse_prebuilt(cache, "noncanonical manifest")
      end
    end

    it "keeps existing local files intact when local cache is already populated" do
      with_release_prebuilt_cache do |cache|
        File.write("recipient/bc_flags.o3", "local")
        expect_raises(Crystal::PrebuiltCache::Refusal, "populated") { cache.seed("bundle", "recipient", prebuilt_pin) }
        File.read("recipient/bc_flags.o3").should eq("local")
      end
    end

    {% unless flag?(:win32) %}
      it "refuses a symbolic link inside the bundle even with matching contents" do
        with_release_prebuilt_cache do |cache|
          path = "bundle/_main.o3.p1of2.o"
          File.delete(path)
          File.symlink("../local/_main.o3.p1of2.o", path)
          refuse_prebuilt(cache, "regular file")
        end
      end
    {% end %}
  end

  describe "multi_module mode" do
    it "exports .o, .hash, stable_numbering.json, and ir_skip_manifest.bin while omitting .bc and local incremental_cache.json" do
      with_multi_module_prebuilt_cache do |cache|
        Dir.children("bundle").any?(&.ends_with?(".bc")).should be_false
        Dir.children("bundle").includes?("incremental_cache.json").should be_false
        seeded = cache.seed("bundle", "recipient", prebuilt_pin)
        seeded.should eq(2)
        File.read("recipient/bc_flags.o3").should eq("mm-settings")
        File.file?("recipient/#{Crystal::PrebuiltCache::PORTABLE_PATHS_MARKER}").should be_true
        Crystal::IrSkip::Manifest.load?("recipient", "salt-value").should_not be_nil
        {"Framework.o3", "Stdlib.o3"}.each_with_index do |stem, index|
          record = Crystal::CachedObjectRecord.read?("recipient/#{stem}.hash")
          record.should_not be_nil
          if record
            record.describes_objects?(["recipient/#{stem}.o"]).should be_true
            record.module_hash.should eq("modhash#{index}")
          end
        end
      end
    end

    it "rejects a one-byte edit in a multi-module .o or ir_skip_manifest.bin" do
      with_multi_module_prebuilt_cache do |cache|
        File.write("bundle/Framework.o3.o", "mm-object-9")
        refuse_prebuilt(cache, "SHA256 mismatch for Framework.o3.o")
      end

      with_multi_module_prebuilt_cache do |cache|
        path = "bundle/#{Crystal::IrSkip::FILENAME}"
        bytes = File.read(path).to_slice.dup
        bytes[0] = bytes[0] ^ 1_u8
        File.open(path, "wb") { |file| file.write(bytes) }
        refuse_prebuilt(cache, "SHA256 mismatch for #{Crystal::IrSkip::FILENAME}")
      end
    end
  end

  describe "portable path normalization helpers" do
    it "preserves relative search entries for applications inside the compiler checkout" do
      with_tempdir do
        root = Dir.current
        Dir.mkdir("first")
        Dir.mkdir("second")
        {"first", "second"}.each do |directory|
          Dir.cd(directory) do
            Crystal::PrebuiltCache.normalize_toolchain_env_value("lib", root).should eq("lib")
          end
        end
      end
    end

    it "normalizes toolchain roots in CRYSTAL_PATH while preserving user entries" do
      raw = ["lib", "/opt/toolchain/share/agent-crystal/src", "/custom/shards"].join(Process::PATH_DELIMITER)
      normalized = Crystal::PrebuiltCache.normalize_toolchain_env_value(raw, "/opt/toolchain")
      normalized.should eq(["lib", "$TOOLCHAIN/share/agent-crystal/src", "/custom/shards"].join(Process::PATH_DELIMITER))
    end

    it "normalizes project and stdlib paths in Program#portable_source_path with dirname/basename round-trip" do
      program = Crystal::Program.new
      program.portable_cache_paths = true
      program.portable_project_root = "/Users/dev/app_alpha"
      program.portable_stdlib_root = "/opt/crystal/share/src"

      nested = program.portable_source_path("/Users/dev/app_alpha/lib/amber/src/amber.cr")
      nested.should eq("lib/amber/src/amber.cr")
      "#{File.dirname(nested)}/#{File.basename(nested)}".should eq(nested)

      top_level = program.portable_source_path("/Users/dev/app_alpha/app.cr")
      top_level.should eq("./app.cr")
      "#{File.dirname(top_level)}/#{File.basename(top_level)}".should eq(top_level)

      stdlib_file = program.portable_source_path("/opt/crystal/share/src/string.cr")
      stdlib_file.should eq("$STDLIB/string.cr")
      "#{File.dirname(stdlib_file)}/#{File.basename(stdlib_file)}".should eq(stdlib_file)
    end

    it "removes registered staging directories through cleanup_staging_directories" do
      with_tempdir do
        staging = File.join(Dir.current, ".prebuilt-test-cleanup")
        Dir.mkdir(staging, 0o700)
        Crystal::PrebuiltCache.register_staging_directory(staging)
        Dir.exists?(staging).should be_true
        Crystal::PrebuiltCache.cleanup_staging_directories
        Dir.exists?(staging).should be_false
      end
    end
  end
end
