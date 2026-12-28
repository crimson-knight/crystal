# crystal: strict
require "digest/sha256"

# Use the same libxml2 as XML.parse, including on hosts without xmllint.
lib LibXML
  fun xmlSchemaNewMemParserCtxt(data : UInt8*, size : Int) : Void*
  fun xmlSchemaFreeParserCtxt(context : Void*)
  fun xmlSchemaParse(context : Void*) : Void*
  fun xmlSchemaFree(schema : Void*)
  fun xmlSchemaNewValidCtxt(schema : Void*) : Void*
  fun xmlSchemaFreeValidCtxt(context : Void*)
  fun xmlSchemaValidateDoc(context : Void*, doc : Node*) : Int
end

private def validate_report(document : XML::Document, xsd : String) : Nil
  parser = LibXML.xmlSchemaNewMemParserCtxt(xsd, xsd.bytesize)
  raise "Cannot create schema parser" unless parser
  schema = LibXML.xmlSchemaParse(parser)
  raise "Cannot read JUnit schema" unless schema
  validator = LibXML.xmlSchemaNewValidCtxt(schema)
  raise "Cannot create schema validator" unless validator
  LibXML.xmlSchemaValidateDoc(validator, document).should eq(0)
ensure
  LibXML.xmlSchemaFreeValidCtxt(validator) if validator
  LibXML.xmlSchemaFree(schema) if schema
  LibXML.xmlSchemaFreeParserCtxt(parser) if parser
end

# Jenkins xUnit plugin, commit 3326501e135a52d9cd1d6010accd228b86caffb6
# src/main/resources/org/jenkinsci/plugins/xunit/types/model/xsd/junit-10.xsd
def check_junit_schema(report : String) : Nil
  xsd = File.read(File.join(__DIR__, "../data/junit-10.xsd"))
  Digest::SHA256.hexdigest(xsd).should eq("5a4f542845cf66fd0f3efdbd1045242824755d23279452916297caf6b2f87a6b")
  # Check the exact report with only the four extra fields declared.
  extended = xsd.sub(%(<xs:element ref="skipped"/>), %(<xs:element ref="skipped"/><xs:element ref="properties"/>))
    .sub(%(<xs:attribute name="classname"), %(<xs:attribute name="file" use="required"/><xs:attribute name="line" type="xs:nonNegativeInteger" use="required"/><xs:attribute name="classname"))
    .sub(%(<xs:attribute name="time" type="SUREFIRE_TIME"/>\n            <xs:attribute name="tests"), %(<xs:attribute name="time" type="SUREFIRE_TIME"/><xs:attribute name="skipped" type="xs:nonNegativeInteger" use="required"/><xs:attribute name="tests"))
  document = XML.parse(report)
  validate_report(document, extended)
  # The published schema accepts the common fields verbatim.
  document.xpath_nodes("/testsuites").each { |root| root.delete("skipped") }
  document.xpath_nodes("//testcase").each do |test|
    test.delete("file")
    test.delete("line")
  end
  document.xpath_nodes("//testcase/properties").each(&.unlink)
  validate_report(document, xsd)
end
