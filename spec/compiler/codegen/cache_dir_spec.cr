require "../../spec_helper"

describe Crystal::CacheDir do
  cache = Crystal::CacheDir.instance

  describe "#dir" do
    it "returns the checked directory" do
      cache.with_throwaway_directory do |root|
        checked = [] of String
        cache.dir { |path| checked << path }.should eq(root)
        checked.should eq([root])
      end
    end

    context "at the boundary of a previously selected root" do
      it "checks the root alone for a missing or ordinary program directory" do
        cache.with_throwaway_directory do |root|
          checked = [] of String
          cache.dir("app.cr") { |candidate| checked << candidate }
          Dir.empty?(root).should be_true
          cache.directory_for("app.cr")
          cache.dir("app.cr") { |candidate| checked << candidate }
          checked.should eq([root, root])
        end
      end

      it "checks a memoized root on each guarded access" do
        cache.with_throwaway_directory do |root|
          cache.dir.should eq(root)
          checked = [] of String
          2.times { cache.dir { |path| checked << path } }
          checked.should eq([root, root])
        end
      end
    end

    context "just past the boundary of a usable root" do
      it "propagates validation errors instead of creating another root" do
        cache.with_throwaway_directory do |root|
          expect_raises(File::NotFoundError, "missing") do
            cache.dir { |path| File.read(File.join(path, "missing")) }
          end
          cache.dir.should eq(root)
          Dir.empty?(root).should be_true
        end
      end
    end
  end

  describe "#directory_for" do
    it "uses the first source in a program" do
      cache.with_throwaway_directory do |root|
        source = Crystal::Compiler::Source.new("first.cr", "1")
        other = Crystal::Compiler::Source.new("last.cr", "2")
        cache.directory_for([source, other]).should eq(File.join(root, "first.cr"))
        Dir.children(root).should eq(["first.cr"])
      end
    end

    context "at the boundary of a new directory" do
      it "creates a single directory for repeated lookups" do
        cache.with_throwaway_directory do |root|
          2.times { cache.directory_for("src/main.cr").should eq(File.join(root, "src-main.cr")) }
          Dir.children(root).should eq(["src-main.cr"])
        end
      end
    end

    context "just past the boundary of a new directory" do
      it "preserves an existing regular file" do
        cache.with_throwaway_directory do |root|
          path = File.join(root, "app.cr")
          File.write(path, "preserved")
          expect_raises(File::Error) { cache.directory_for("app.cr") }
          File.read(path).should eq("preserved")
        end
      end
    end
  end

  describe "#join" do
    it "prefixes a leaf with the selected root" do
      cache.with_throwaway_directory do |root|
        cache.join("a").should eq(File.join(root, "a"))
      end
    end

    context "at the boundary of a real entry" do
      it "joins an existing directory" do
        cache.with_throwaway_directory do
          path = cache.directory_for("a.cr")
          cache.join("a.cr").should eq(path)
        end
      end
    end

    context "just past the boundary of a real entry" do
      it "does not create a missing child or parent" do
        cache.with_throwaway_directory do |root|
          path = cache.join("missing/a")
          path.should eq(File.join(root, "missing/a"))
          File.exists?(path).should be_false
          Dir.empty?(root).should be_true
        end
      end
    end
  end

  describe "#cleanup" do
    it "allows an empty root" do
      cache.with_throwaway_directory do |root|
        cache.cleanup
        Dir.empty?(root).should be_true
      end
    end

    context "at the boundary of ten directories" do
      it "keeps all ten" do
        cache.with_throwaway_directory do |root|
          10.times { |index| cache.directory_for("app#{index}.cr") }
          cache.cleanup
          Dir.children(root).size.should eq(10)
        end
      end
    end

    context "just past the boundary of ten directories" do
      it "removes the oldest of eleven and preserves unrelated files" do
        cache.with_throwaway_directory do |root|
          oldest = cache.directory_for("old.cr")
          File.touch(oldest, Time.utc - 1.day)
          10.times { |index| cache.directory_for("app#{index}.cr") }
          File.write(File.join(root, "sentinel"), "kept")
          cache.cleanup
          Dir.exists?(oldest).should be_false
          Dir.children(root).size.should eq(11)
          File.read(File.join(root, "sentinel")).should eq("kept")
        end
      end
    end
  end
end
