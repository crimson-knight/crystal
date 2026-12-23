::Regex.new("\\bJOIN\\s+([A-Za-z_][A-Za-z0-9_]*)(?:\\s+(?:AS\\s+)?(?!ON\\b|USING\\b|INNER\\b|LEFT\\b|RIGHT\\b|FULL\\b|CROSS\\b|NATURAL\\b|JOIN\\b)([A-Za-z_][A-Za-z0-9_]*))?", ::Regex::Options.new(1))
