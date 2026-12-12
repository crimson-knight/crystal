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

# Keeps the outer hash valid so a malformed record reaches staged validation.
private def replace_pinned_payload(filename : String, bytes : String) : Nil
  path = "bundle/#{filename}"
  original = Crystal::PrebuiltCache.sha256(path)
  File.write(path, bytes)
  manifest = "bundle/manifest.json"
  File.write(manifest, File.read(manifest).sub(original, Crystal::PrebuiltCache.sha256(path)))
end

private def prebuilt_refusal(cache : Crystal::PrebuiltCache) : String
  error = expect_raises(Crystal::PrebuiltCache::Refusal) { cache.seed("bundle", "recipient", prebuilt_pin) }
  Dir.empty?("recipient").should be_true
  Dir.children(".").sort.should eq(%w(bundle local recipient))
  error.message || raise "missing refusal reason"
end

describe Crystal::PrebuiltCache do
  describe ".new" do
    it "selects partitioned release builds by default" do
      with_release_prebuilt_cache { |cache| cache.mode.should eq("release_partitions") }
    end

    context "at the boundary for the partition count" do
      it "accepts the last count that fits the digest budget without allocating its roster" do
        with_release_prebuilt_cache do |cache|
          Crystal::PrebuiltCache.new(cache.key, 32_768, "settings").partition_count.should eq(32_768)
        end
      end

      it "supports two release partitions" do
        with_release_prebuilt_cache { |cache| cache.partition_count.should eq(2) }
      end
    end

    context "just past the boundary for the partition count" do
      it "refuses the first impossible count at construction" do
        with_release_prebuilt_cache do |cache|
          expect_raises(Crystal::PrebuiltCache::Refusal, "oversized manifest") do
            Crystal::PrebuiltCache.new(cache.key, 32_769, "settings")
          end
        end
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
    end
  end

  describe ".check_partition_count" do
    it "accepts a partition pair" do
      Crystal::PrebuiltCache.check_partition_count(2).should be_nil
    end

    context "at the boundary of the digest budget" do
      it "admits the last count before roster encoding" do
        Crystal::PrebuiltCache.check_partition_count(32_768).should be_nil
      end
    end

    context "just past the boundary of the digest budget" do
      it "rejects underflow and overflow before allocation" do
        expect_raises(Crystal::PrebuiltCache::Refusal, "at least two release partitions") do
          Crystal::PrebuiltCache.check_partition_count(1)
        end
        expect_raises(Crystal::PrebuiltCache::Refusal, "oversized manifest") do
          Crystal::PrebuiltCache.check_partition_count(32_769)
        end
      end
    end
  end

  describe ".check_size" do
    it "accepts a nonempty file within the remaining budget" do
      Crystal::PrebuiltCache.check_size("a", 1_i64, 2_i64).should be_nil
    end

    context "at the boundary for a payload" do
      it "allows the last available byte" do
        limit = Crystal::PrebuiltCache::MAX_FILE_BYTES.to_i64
        remaining = Crystal::PrebuiltCache::MAX_BUNDLE_BYTES.to_i64
        Crystal::PrebuiltCache.check_size("a", limit, remaining)
        Crystal::PrebuiltCache.check_size("a", limit, limit)
        Crystal::PrebuiltCache.check_size("a", 1_i64, 1_i64).should be_nil
      end
    end

    context "just past the boundary for a payload" do
      it "rejects empty files and overflow before copying" do
        limit = Crystal::PrebuiltCache::MAX_FILE_BYTES.to_i64
        remaining = Crystal::PrebuiltCache::MAX_BUNDLE_BYTES.to_i64
        expect_raises(Crystal::PrebuiltCache::Refusal, "oversized file: a") { Crystal::PrebuiltCache.check_size("a", limit + 1, remaining) }
        expect_raises(Crystal::PrebuiltCache::Refusal, "oversized bundle") { Crystal::PrebuiltCache.check_size("a", limit, limit - 1) }
        expect_raises(Crystal::PrebuiltCache::Refusal, "empty file: a") { Crystal::PrebuiltCache.check_size("a", 0_i64, remaining) }
      end
    end
  end

  describe ".check_read_only_root" do
    it "leaves sibling paths untouched" do
      with_release_prebuilt_cache do
        Crystal::PrebuiltCache.check_read_only_root("bundle", "local", "app", "other")
        Dir.children(".").sort.should eq(%w(bundle local recipient))
      end
    end

    context "at the boundary of the shipped directory" do
      it "distinguishes a shared prefix from a child" do
        with_release_prebuilt_cache do
          Crystal::PrebuiltCache.check_read_only_root("bundle", "bundle-other", "bundle-app", nil).should be_nil
        end
      end
    end

    context "just past the boundary of the shipped directory" do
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
      {% end %}
    end
  end

  describe ".check_export_root" do
    it "admits a separate export tree" do
      with_tempdir { Crystal::PrebuiltCache.check_export_root("bundle", "cache").should be_nil }
    end

    context "at the boundary of the writable cache" do
      it "allows a sibling with a shared prefix" do
        with_tempdir { Crystal::PrebuiltCache.check_export_root("cache-bundle", "cache").should be_nil }
      end
    end

    context "just past the boundary of the writable cache" do
      it "refuses identical and nested names before either directory exists" do
        with_tempdir do
          {"cache", "cache/bundle", "cache/new/bundle"}.each do |path|
            expect_raises(Crystal::PrebuiltCache::Refusal, "export destination overlaps") do
              Crystal::PrebuiltCache.check_export_root(path, "cache")
            end
          end
          expect_raises(Crystal::PrebuiltCache::Refusal, "export destination overlaps") do
            Crystal::PrebuiltCache.check_export_root("cache", "cache/nested")
          end
          File.exists?("cache").should be_false
        end
      end
    end
  end

  describe ".check_export_destination" do
    {% if flag?(:darwin) %}
      context "at the boundary of a companion name" do
        it "permits a distinct sibling" do
          with_tempdir { Crystal::PrebuiltCache.check_export_destination("app.dwarf.tmp2", "app").should be_nil }
        end
      end

      context "just past the boundary of a companion name" do
        it "reserves companion paths through an alias and a parent component" do
          with_tempdir do
            Dir.mkdir_p("local/nested")
            File.symlink("local/nested", "alias")
            {"app.dwarf", "app.dwarf.tmp", "APP.DWARF"}.each do |filename|
              expect_raises(Crystal::PrebuiltCache::Refusal, "destination is a DWARF companion") do
                Crystal::PrebuiltCache.check_export_destination("alias/../#{filename}", "local/app")
              end
            end
          end
        end

        it "protects a supplied directory named for a companion" do
          with_tempdir do
            {"app.dwarf", "app.dwarf.tmp"}.each do |directory|
              Dir.mkdir(directory)
              expect_raises(Crystal::PrebuiltCache::Refusal, "overlaps") do
                Crystal::PrebuiltCache.check_read_only_root(directory, "local", "app", nil)
              end
            end
          end
        end
      end
    {% end %}

    it "allows a fresh name in the working directory" do
      with_release_prebuilt_cache do
        Crystal::PrebuiltCache.check_export_destination("fresh", "app")
        File.exists?("fresh").should be_false
      end
    end

    context "at the boundary of a new writable path" do
      it "accepts a sibling of the output under an existing directory" do
        with_release_prebuilt_cache do
          Crystal::PrebuiltCache.check_export_destination("local/fresh", "local/app")
          File.exists?("local/fresh").should be_false
        end
      end
    end

    context "just past the boundary of a new writable path" do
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

      {% unless flag?(:win32) %}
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
    end
  end

  describe ".sha256" do
    it "matches the manifest digest returned by the exporter" do
      with_release_prebuilt_cache do |cache|
        cache.export("local", "other").should eq(prebuilt_pin)
      end
    end

    context "at the boundary of a regular file" do
      it "hashes an empty regular file" do
        with_tempdir do
          File.write("blank", "")
          Crystal::PrebuiltCache.sha256("blank").should eq("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        end
      end
    end

    context "just past the boundary of a regular file" do
      it "refuses a directory and a missing file" do
        with_tempdir do
          expect_raises(Crystal::PrebuiltCache::Refusal, "regular file") { Crystal::PrebuiltCache.sha256(".") }
          expect_raises(File::Error, "missing") { Crystal::PrebuiltCache.sha256("missing") }
        end
      end
    end
  end

  describe "#export" do
    it "requires the current session salt when the compiler supplies it" do
      with_multi_module_prebuilt_cache do |cache|
        expect_raises(Crystal::PrebuiltCache::Refusal, "invalid ir_skip_manifest.bin") do
          cache.export("local", "fresh", ["Framework.o3.o"], ir_skip_salt: "different-session")
        end
        File.exists?("fresh").should be_false
        Dir.glob(".prebuilt-*").should be_empty
        pin = cache.export("local", "fresh", ["Framework.o3.o"], ir_skip_salt: "salt-value")
        cache.seed("fresh", "recipient", pin).should eq(1)
      end
    end

    context "at the boundary of a flat filename" do
      it "round trips a module whose hash filename is exactly 255 bytes" do
        with_multi_module_prebuilt_cache do |cache|
          stem = "a" * 250
          "#{stem}.hash".bytesize.should eq(255)
          File.rename("local/Framework.o3.o", "local/#{stem}.o")
          File.rename("local/Framework.o3.hash", "local/#{stem}.hash")
          pin = cache.export("local", "long", ["#{stem}.o"])
          cache.seed("long", "recipient", pin).should eq(1)
          File.read("recipient/#{stem}.o").should eq("mm-object-0")
          File.file?("recipient/#{stem}.hash").should be_true
        end
      end
    end

    context "just past the boundary of a flat filename" do
      it "refuses a 256-byte name on either route before opening any payload" do
        with_multi_module_prebuilt_cache do |cache|
          stem = "a" * 249 + "é"
          "#{stem}.hash".bytesize.should eq(256)
          expect_raises(Crystal::PrebuiltCache::Refusal, "cache roster mismatch") do
            cache.export("local", "long", ["#{stem}.o"])
          end
          path = "bundle/manifest.json"
          File.write(path, File.read(path).gsub("Framework.o3", stem))
          prebuilt_refusal(cache).should eq("cache roster mismatch")
        end
      end

      it "refuses a missing module stem and a missing extension" do
        with_multi_module_prebuilt_cache do |cache|
          {".o", "unit"}.each do |filename|
            expect_raises(Crystal::PrebuiltCache::Refusal, "module roster mismatch") do
              cache.export("local", "out", [filename])
            end
            File.exists?("out").should be_false
          end
        end
      end
    end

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

    context "at the boundary of one linked module" do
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
    end

    context "just past the boundary of one linked module" do
      it "refuses changed, empty and missing local flags before publishing" do
        with_multi_module_prebuilt_cache do |cache|
          flags = "local/bc_flags.o3"
          {"mm-settingX", ""}.each do |value|
            File.write(flags, value)
            expect_raises(Crystal::PrebuiltCache::Refusal, "local flags mismatch") do
              cache.export("local", "out", ["Framework.o3.o"])
            end
          end
          File.delete(flags)
          expect_raises(File::NotFoundError, "bc_flags.o3") do
            cache.export("local", "out", ["Framework.o3.o"])
          end
          File.exists?("out").should be_false
        end
      end

      it "refuses stale release stamps or missing IR metadata and removes staging" do
        with_release_prebuilt_cache do |cache|
          File.write("local/_main.o3.p0of2.o", "new size")
          expect_raises(Crystal::PrebuiltCache::Refusal, "missing or stale partition") { cache.export("local", "out") }
          Dir.children(".").sort.should eq(%w(bundle local recipient))
        end
        with_multi_module_prebuilt_cache do |cache|
          File.delete("local/ir_skip_manifest.bin")
          expect_raises(File::NotFoundError, "ir_skip_manifest.bin") do
            cache.export("local", "out", ["Framework.o3.o"])
          end
          Dir.children(".").sort.should eq(%w(bundle local recipient))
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
          prebuilt_refusal(cache).should contain("module roster mismatch")
        end
      end
    end
  end

  describe "#seed" do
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

    context "at the boundary of a pinned bundle" do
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
    end

    context "just past the boundary of a pinned bundle" do
      {% unless flag?(:win32) %}
        it "rejects aliases at either endpoint and a nested recipient" do
          with_release_prebuilt_cache do |cache|
            pin = prebuilt_pin
            File.symlink("bundle", "source-link")
            File.symlink("recipient", "destination-link")
            expect_raises(Crystal::PrebuiltCache::Refusal, "invalid cache directory") { cache.seed("source-link", "recipient", pin) }
            expect_raises(Crystal::PrebuiltCache::Refusal, "invalid local cache") { cache.seed("bundle", "destination-link", pin) }
            Dir.mkdir("bundle/empty")
            expect_raises(Crystal::PrebuiltCache::Refusal, "overlapping cache directories") { cache.seed("bundle", "bundle/empty", pin) }
            Dir.empty?("recipient").should be_true
            Dir.empty?("bundle/empty").should be_true
          end
        end
      {% end %}

      it "checks object sizes against both authenticated record formats before rebinding" do
        with_release_prebuilt_cache do |cache|
          replace_pinned_payload("_main.o3.p0of2.o", "x")
          prebuilt_refusal(cache).should contain("object size mismatch for _main.o3.p0of2")
        end
        with_multi_module_prebuilt_cache do |cache|
          replace_pinned_payload("Framework.o3.o", "x")
          prebuilt_refusal(cache).should contain("object size mismatch for Framework.o3")
        end
      end

      it "refuses empty bitcode and module hashes even with matching payload digests" do
        with_release_prebuilt_cache do |cache|
          record = "_main.o3.p0of2.partition"
          replace_pinned_payload(record, File.read("bundle/#{record}").sub("hash0", ""))
          prebuilt_refusal(cache).should contain("empty partition hash")
        end
        with_multi_module_prebuilt_cache do |cache|
          record = "Framework.o3.hash"
          replace_pinned_payload(record, File.read("bundle/#{record}").sub("modhash0", ""))
          prebuilt_refusal(cache).should contain("empty module hash")
        end
      end

      it "rolls back a correctly hashed but malformed numbering file" do
        with_multi_module_prebuilt_cache do |cache|
          replace_pinned_payload("stable_numbering.json", "{")
          expect_raises(JSON::ParseException) { cache.seed("bundle", "recipient", prebuilt_pin) }
          Dir.empty?("recipient").should be_true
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

      it "refuses an empty manifest, malformed JSON and invalid UTF-8 before publication" do
        with_release_prebuilt_cache do |cache|
          path = "bundle/manifest.json"
          File.write(path, "")
          prebuilt_refusal(cache).should contain("empty manifest")
          File.write(path, "{")
          expect_raises(JSON::ParseException, "Unexpected token: <EOF>") { cache.seed("bundle", "recipient", prebuilt_pin) }
          Dir.empty?("recipient").should be_true
          File.write(path, Bytes[0xff])
          prebuilt_refusal(cache).should contain("invalid manifest encoding")
        end
      end

      it "refuses an empty object and a missing object separately" do
        with_release_prebuilt_cache do |cache|
          path = "bundle/_main.o3.p0of2.o"
          File.write(path, "")
          prebuilt_refusal(cache).should contain("empty file: _main.o3.p0of2.o")
          File.delete(path)
          prebuilt_refusal(cache).should contain("cache roster mismatch")
        end
      end

      it "rejects one changed object byte with identical file size" do
        with_release_prebuilt_cache do |cache|
          File.write("bundle/_main.o3.p1of2.o", "object0")
          prebuilt_refusal(cache).should contain("SHA256 mismatch for _main.o3.p1of2.o")
        end
      end

      it "verifies every file hash before parsing any partition record" do
        with_release_prebuilt_cache do |cache|
          path = "bundle/_main.o3.p1of2.partition"
          File.write(path, File.read(path).sub("hash1", "hash2"))
          prebuilt_refusal(cache).should contain("SHA256 mismatch for _main.o3.p1of2.partition")
        end
      end

      it "rejects one changed byte in stable_numbering.json" do
        with_release_prebuilt_cache do |cache|
          path = "bundle/#{Crystal::StableNumbering::FILENAME}"
          File.write(path, File.read(path).sub("String", "Strinh"))
          prebuilt_refusal(cache).should contain("SHA256 mismatch for #{Crystal::StableNumbering::FILENAME}")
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
          prebuilt_refusal(cache).should contain("oversized manifest")
        end
      end

      it "refuses a foreign file or a missing pair member" do
        with_release_prebuilt_cache do |cache|
          File.write("bundle/infer_program.bin", "snapshot")
          prebuilt_refusal(cache).should contain("roster mismatch")
          File.delete("bundle/infer_program.bin")
          File.delete("bundle/_main.o3.p0of2.o")
          prebuilt_refusal(cache).should contain("roster mismatch")
        end
      end

      it "refuses traversal paths, duplicate entries, wrong format_version, wrong mode, and duplicate JSON keys" do
        with_release_prebuilt_cache do |cache|
          path = "bundle/manifest.json"
          encoded = File.read(path)
          ["../outside", "_main.o3.p0of2.o"].each do |replacement|
            File.write(path, encoded.sub("_main.o3.p1of2.o", replacement))
            prebuilt_refusal(cache).should contain("roster mismatch")
          end
          File.write(path, encoded.sub(%("format_version":2), %("format_version":3)))
          prebuilt_refusal(cache).should contain("format version mismatch")
          File.write(path, encoded.sub(%("mode":"release_partitions"), %("mode":"multi_module")))
          prebuilt_refusal(cache).should contain("cache mode mismatch")
          File.write(path, encoded.sub("{", %({"format_version":2,)))
          prebuilt_refusal(cache).should contain("noncanonical manifest")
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
            prebuilt_refusal(cache).should contain("regular file")
          end
        end
      {% end %}

      it "rejects a one-byte edit in a multi-module .o or ir_skip_manifest.bin" do
        with_multi_module_prebuilt_cache do |cache|
          File.write("bundle/Framework.o3.o", "mm-object-9")
          prebuilt_refusal(cache).should contain("SHA256 mismatch for Framework.o3.o")
        end

        with_multi_module_prebuilt_cache do |cache|
          path = "bundle/#{Crystal::IrSkip::FILENAME}"
          bytes = File.read(path).to_slice.dup
          bytes[0] = bytes[0] ^ 1_u8
          File.open(path, "wb") { |file| file.write(bytes) }
          prebuilt_refusal(cache).should contain("SHA256 mismatch for #{Crystal::IrSkip::FILENAME}")
        end
      end
    end
  end

  describe ".normalize_toolchain_env_value" do
    it "normalizes toolchain roots in CRYSTAL_PATH while preserving user entries" do
      raw = ["lib", "/opt/toolchain/share/agent-crystal/src", "/custom/shards"].join(Process::PATH_DELIMITER)
      normalized = Crystal::PrebuiltCache.normalize_toolchain_env_value(raw, "/opt/toolchain")
      normalized.should eq(["lib", "$TOOLCHAIN/share/agent-crystal/src", "/custom/shards"].join(Process::PATH_DELIMITER))
    end

    context "at the boundary of the installation directory" do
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
    end

    context "just past the boundary of the installation directory" do
      it "preserves an unrelated prefix and an absent variable" do
        Crystal::PrebuiltCache.normalize_toolchain_env_value("/opt/tools2", "/opt/tools").should_not eq("$TOOLCHAIN2")
        Crystal::PrebuiltCache.normalize_toolchain_env_value(nil, "/opt/tools").should be_nil
      end
    end
  end

  describe ".register_staging_directory" do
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

    context "at the boundary of staging ownership" do
      it "can unregister a staging directory before cleanup" do
        with_tempdir do
          Dir.mkdir("kept")
          Crystal::PrebuiltCache.register_staging_directory("kept")
          Crystal::PrebuiltCache.unregister_staging_directory("kept")
          Crystal::PrebuiltCache.cleanup_staging_directories
          Dir.exists?("kept").should be_true
        end
      end
    end

    context "just past the boundary of staging ownership" do
      it "tolerates an already removed directory" do
        with_tempdir do
          Crystal::PrebuiltCache.register_staging_directory("removed")
          Crystal::PrebuiltCache.cleanup_staging_directories
          Dir.exists?("removed").should be_false
        end
      end
    end
  end

  describe ".cleanup_staging_directories" do
    it "cleans every active directory" do
      with_tempdir do
        %w(one two).each do |path|
          Dir.mkdir(path)
          Crystal::PrebuiltCache.register_staging_directory(path)
        end
        Crystal::PrebuiltCache.cleanup_staging_directories
        Dir.children(".").should be_empty
      end
    end

    context "at the boundary of one cleanup cycle" do
      it "is harmless with an empty registry" do
        with_tempdir do
          Crystal::PrebuiltCache.cleanup_staging_directories
          Dir.children(".").should be_empty
        end
      end
    end

    context "just past the boundary of one cleanup cycle" do
      it "forgets a published name after the first cleanup" do
        with_tempdir do
          Dir.mkdir("stage")
          Crystal::PrebuiltCache.register_staging_directory("stage")
          Crystal::PrebuiltCache.cleanup_staging_directories
          Dir.exists?("stage").should be_false
          Dir.mkdir("stage")
          Crystal::PrebuiltCache.cleanup_staging_directories
          Dir.exists?("stage").should be_true
        end
      end
    end
  end
end

describe Crystal::PrebuiltCache::Key do
  describe "#verify" do
    it "accepts the key of the current compiler" do
      with_release_prebuilt_cache { |cache| cache.key.verify(cache.key).should be_nil }
    end

    context "at the boundary of an exact build match" do
      it "accepts the complete serialized key" do
        with_release_prebuilt_cache do |cache|
          Crystal::PrebuiltCache::Key.from_json(cache.key.to_json).verify(cache.key).should be_nil
        end
      end
    end

    context "just past the boundary of an exact build match" do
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
            prebuilt_refusal(cache).should contain("#{label} mismatch")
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
    end
  end
end

describe Crystal::IrSkip::Manifest do
  describe "#save" do
    it "confirms replacement of an existing manifest" do
      with_multi_module_prebuilt_cache do
        Crystal::IrSkip::Manifest.new("current").save("local").should be_true
        Crystal::IrSkip::Manifest.load?("local", "current").should_not be_nil
        Crystal::IrSkip::Manifest.load?("local", "salt-value").should be_nil
      end
    end

    context "at the boundary of publication" do
      it "creates the first manifest in an empty directory" do
        with_tempdir do
          Crystal::IrSkip::Manifest.new("first").save(".").should be_true
          Crystal::IrSkip::Manifest.load?(".", "first").should_not be_nil
        end
      end
    end

    context "just past the boundary of publication" do
      it "reports a missing parent or a failed rename and cleans up" do
        with_tempdir do
          manifest = Crystal::IrSkip::Manifest.new("first")
          manifest.save("missing").should be_false
          Dir.mkdir(Crystal::IrSkip::FILENAME)
          manifest.save(".").should be_false
          Dir.children(".").should eq([Crystal::IrSkip::FILENAME])
        end
      end
    end
  end

  describe ".load?" do
    it "reads the recorded salt" do
      with_multi_module_prebuilt_cache do |cache|
        Crystal::IrSkip::Manifest.load?("local", "salt-value").should_not be_nil
      end
    end

    context "at the boundary of the binary format" do
      it "accepts zero recorded units" do
        with_multi_module_prebuilt_cache do |cache|
          record = Crystal::IrSkip::Manifest.load?("local", nil) || raise "missing manifest"
          record.units_by_name.should be_empty
        end
      end
    end

    context "just past the boundary of the binary format" do
      it "rejects a forged length in authenticated IR metadata before allocation" do
        with_multi_module_prebuilt_cache do |cache|
          path = "bundle/#{Crystal::IrSkip::FILENAME}"
          old_hash = Crystal::PrebuiltCache.sha256(path)
          File.write(path, Bytes[0xff, 0xff, 0xff, 0x7f])
          manifest = "bundle/manifest.json"
          File.write(manifest, File.read(manifest).sub(old_hash, Crystal::PrebuiltCache.sha256(path)))
          prebuilt_refusal(cache).should contain("invalid ir_skip_manifest.bin")
        end
      end

      it "refuses a trailing byte or a missing file" do
        with_multi_module_prebuilt_cache do |cache|
          path = "local/#{Crystal::IrSkip::FILENAME}"
          File.write(path, File.read(path) + "x")
          Crystal::IrSkip::Manifest.load?("local", nil).should be_nil
          File.delete(path)
          Crystal::IrSkip::Manifest.load?("local", nil).should be_nil
        end
      end
    end
  end
end

describe Crystal::Program do
  describe "#portable_source_path" do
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

    context "at the boundary of an app root" do
      it "keeps the dot for a file directly under the root" do
        program = Crystal::Program.new
        program.portable_cache_paths = true
        program.portable_project_root = "/app"
        program.portable_source_path("/app/a.cr").should eq("./a.cr")
      end
    end

    context "just past the boundary of an app root" do
      it "preserves a sibling path and a path without a configured root" do
        program = Crystal::Program.new
        program.portable_cache_paths = true
        program.portable_source_path("/app/a.cr").should_not eq("./a.cr")
        program.portable_project_root = "/app"
        program.portable_source_path("/apps/a.cr").should eq("/apps/a.cr")
      end
    end
  end
end

describe Crystal::PartitionObjectRecord::SymbolName do
  describe ".to_json" do
    it "retains readable symbols" do
      JSON.build { |io| Crystal::PartitionObjectRecord::SymbolName.to_json("plain", io) }.should eq(%("plain"))
    end

    context "at the boundary of a text symbol" do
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
    end

    context "just past the boundary of a text symbol" do
      it "encodes a leading NUL without colliding with plain text" do
        encoded = JSON.build { |io| Crystal::PartitionObjectRecord::SymbolName.to_json("\0a", io) }
        encoded.should_not eq("\0a".to_json)
        encoded.should eq(("\0" + "0061").to_json)
      end
    end
  end

  describe ".from_json" do
    it "reads plain strings" do
      Crystal::PartitionObjectRecord::SymbolName.from_json(JSON::PullParser.new(%("foo"))).should eq("foo")
    end

    context "at the boundary of a complete hex byte" do
      it "decodes a single byte" do
        encoded = "\0ff".to_json
        Crystal::PartitionObjectRecord::SymbolName.from_json(JSON::PullParser.new(encoded)).should eq("\xff")
      end
    end

    context "just past the boundary of a complete hex byte" do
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
  end
end
