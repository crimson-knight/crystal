require "../../spec_helper"
require "compiler/crystal/syntax"
require "../../../../src/crystal/vendor/beryl"
require "file_utils"

# A program can load the compiler's syntax and the vendored Beryl together, as
# formatters and linters do. Inside `Crystal`, `Path` is then a syntax node;
# inside `Crystal::Beryl` it stays the file path.
module Crystal
  private PATH_INSIDE_THE_COMPILER = Path

  describe "Crystal::Beryl with the compiler's syntax loaded" do
    it "reads a certificate directory" do
      with_tempfile("beryl-with-compiler-syntax") do |directory|
        FileUtils.mkdir_p(directory)
        File.copy(datapath("beryl_client_certificates", "ca.pem"), File.join(directory, "00000001.0"))
        store = Beryl::Certificates::TrustStore.from_directory(directory)
        store.list_of_certificates.size.should eq 1
      end
    end

    it "leaves Crystal::Path the syntax node" do
      node = Parser.parse("Foo::Bar")
      node.should be_a(Crystal::Path)
      node.as(Crystal::Path).names.should eq ["Foo", "Bar"]
      PATH_INSIDE_THE_COMPILER.should eq Crystal::Path
      (Crystal::Path < Crystal::ASTNode).should be_true
      Crystal::Beryl::Path.should eq ::Path
    end
  end
end
