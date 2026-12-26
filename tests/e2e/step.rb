# Prints the run block of one named workflow step, so the pass runs the real code.
require "yaml"
w = YAML.load_file("/slipway/.github/workflows/#{ARGV[0]}.yml")
s = w["jobs"].values.first["steps"].find { |x| x["name"] == ARGV[1] } or abort "no step #{ARGV[1]}"
puts s.fetch("run")
