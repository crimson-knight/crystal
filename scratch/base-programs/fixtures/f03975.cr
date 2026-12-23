require "prelude"

class ListOfMatches(T) < Array(T)
end

class CountByName(K, V) < Hash(K, V)
end

list_of_matches = ListOfMatches(String).new
"2026-11-22".scan(/[0-9]+/) { |match| list_of_matches << match[0] }
count_by_name = CountByName(String, Int32).new
count_by_name["matches"] = list_of_matches.size
list_of_matches.first.to_i + count_by_name["matches"]
