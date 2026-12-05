require "yaml"

def tracks_typos_major?(yaml)
  YAML.safe_load(yaml).fetch("updates").any? do |update|
    update.values_at("package-ecosystem", "directory", "versioning-strategy") ==
      ["pip", "/.github/typos", "increase-if-necessary"]
  end
end

valid_update = <<~YAML
  version: 2
  updates:
    - package-ecosystem: "pip"
      directory: "/.github/typos"
      schedule:
        interval: weekly
      versioning-strategy: increase-if-necessary
YAML

wrong_directory = valid_update.sub(
  'directory: "/.github/typos"',
  'directory: "/.github/other" # directory: "/.github/typos"'
)
wrong_strategy = valid_update.sub(
  "versioning-strategy: increase-if-necessary",
  "versioning-strategy: widen # versioning-strategy: increase-if-necessary"
)

raise "Expected the valid fixture to track typos" unless tracks_typos_major?(valid_update)
raise "Accepted an incorrect active directory" if tracks_typos_major?(wrong_directory)
raise "Accepted an incorrect active versioning strategy" if tracks_typos_major?(wrong_strategy)

config = File.read(File.join(__dir__, "../.github/dependabot.yml"))
unless tracks_typos_major?(config)
  raise "Expected a pip update for /.github/typos with versioning-strategy increase-if-necessary"
end

github_actions = YAML.safe_load(config).fetch("updates").find do |update|
  update.fetch("package-ecosystem") == "github-actions"
end
typos_ignore = github_actions&.fetch("ignore", [])&.find do |ignore|
  ignore.fetch("dependency-name", nil) == "crate-ci/typos"
end
expected_update_types = ["version-update:semver-patch", "version-update:semver-minor"]
unless typos_ignore && typos_ignore.fetch("update-types", []).sort == expected_update_types.sort
  raise "Expected a scoped crate-ci/typos ignore for semver patch and minor updates only"
end

puts "Dependabot tracking: checked-in config and valid fixture accepted, both comment fixtures rejected"
