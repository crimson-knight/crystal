require "../../../extra/mine/globbed/*"
puts {{ @top_level.methods.find(&.name.==("second_file")).annotation(Crystal::MethodBounds) ? "bounded" : "plain" }}
puts second_file(1)
