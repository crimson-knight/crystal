require "spec"
require "compiler/crystal/syntax"
require "compiler/crystal/util"
require "../support/tempfile"

describe Crystal do
  describe ".relative_filename" do
    context "at the boundary" do
      it "keeps the directory itself and shortens paths inside it" do
        with_tempdir("app") do
          current = Dir.current
          Crystal.relative_filename(current).should eq(current)
          Crystal.relative_filename(File.join(current, "a.cr")).should eq("a.cr")
          Crystal.relative_filename(File.join(current, "lib", "a.cr")).should eq(File.join("lib", "a.cr"))
        end
      end

      it "keeps the root itself and shortens its children" do
        Dir.cd(File.expand_path("/")) do
          root = Dir.current
          Crystal.relative_filename(root).should eq(root)
          Crystal.relative_filename(File.join(root, "a.cr")).should eq("a.cr")
        end
      end
    end

    context "just past the boundary" do
      it "preserves sibling paths even when they share a prefix" do
        with_tempdir("app") do
          sibling = File.join("#{Dir.current}-cache", "a.bc")
          Crystal.relative_filename(sibling).should eq(sibling)
          source = File.expand_path("../application.cr")
          Crystal.relative_filename(source).should eq(source)
          other = File.expand_path("../ap/a.cr")
          Crystal.relative_filename(other).should eq(other)
        end
      end

      it "names the missing sibling in a file error" do
        with_tempdir("app") do
          source = File.expand_path("../application.cr")
          expect_raises(File::NotFoundError, "application.cr") do
            File.read(Crystal.relative_filename(source))
          end
        end
      end
    end

    it "passes through empty and missing filenames" do
      Crystal.relative_filename("").should eq("")
      Crystal.relative_filename(nil).should be_nil
    end

    it "preserves virtual file identity" do
      file = Crystal::VirtualFile.new(Crystal::Macro.new("example", [] of Crystal::Arg, Crystal::Nop.new), "1", nil)
      Crystal.relative_filename(file).should be(file)
    end
  end

  describe "normalize_path" do
    sep = {{ flag?(:win32) ? "\\" : "/" }}

    it { Crystal.normalize_path("a").should eq ".#{sep}a" }
    it { Crystal.normalize_path("./a/b").should eq ".#{sep}a#{sep}b" }
    it { Crystal.normalize_path("../a/b").should eq ".#{sep}..#{sep}a#{sep}b" }
    it { Crystal.normalize_path("/foo/bar").should eq "#{sep}foo#{sep}bar" }

    {% if flag?(:win32) %}
      it { Crystal.normalize_path("C:\\foo\\bar").should eq "C:\\foo\\bar" }
      it { Crystal.normalize_path("C:foo\\bar").should eq "C:foo\\bar" }
      it { Crystal.normalize_path("\\foo\\bar").should eq "\\foo\\bar" }
      it { Crystal.normalize_path("foo\\bar").should eq ".\\foo\\bar" }
    {% end %}
  end
end
