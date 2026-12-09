defmodule AlchemyCore.RulesetNeutralityTest do
  @moduledoc """
  S8: the core ruleset contract and facade stay game-neutral.

  Scans only core sources: the `Alchemy.Ruleset` behaviour, its
  `Resolution` and `Error` types, the `AlchemyCore.Ruleset` facade, and any
  other core module declaring `@behaviour Alchemy.Ruleset`. Each required
  path must exist, so this test cannot pass vacuously before the contract
  is written. Open Legend names may still appear in config, tests, docs, and
  plugin code; none of those are scanned.
  """
  use ExUnit.Case, async: true

  @core Path.expand("..", __DIR__)

  @required [
    "lib/alchemy/ruleset.ex",
    "lib/alchemy/ruleset/resolution.ex",
    "lib/alchemy/ruleset/error.ex",
    "lib/alchemy_core/ruleset.ex"
  ]

  # Open Legend attribute, defense, boon, bane, and feat vocabulary, plus the
  # game's name. Generic words that also name core concepts (resolve, will,
  # creation, energy, movement, ...) are left out to avoid false positives.
  @forbidden ~r/\b(open[ _]?legend|legend[ _]points?|agility|fortitude|perception|deception|persuasion|alteration|entropy|prescience|toughness|influence|protection|boons?|banes?|feats?)\b/i

  test "core ruleset contract and facade contain no Open Legend formulas" do
    missing = Enum.reject(@required, &File.exists?(Path.join(@core, &1)))
    assert missing == [], "core ruleset contract sources are missing: #{inspect(missing)}"

    implementers =
      Path.join(@core, "lib/**/*.ex")
      |> Path.wildcard()
      |> Enum.filter(&(File.read!(&1) =~ ~r/@behaviour\s+Alchemy\.Ruleset\b/))
      |> Enum.map(&Path.relative_to(&1, @core))

    offenders =
      for path <- Enum.uniq(@required ++ implementers),
          {line, number} <-
            Enum.with_index(File.read!(Path.join(@core, path)) |> String.split("\n"), 1),
          Regex.match?(@forbidden, line) do
        "#{path}:#{number}: #{String.trim(line)}"
      end

    assert offenders == [],
           "Open Legend terms found in core ruleset sources:\n" <> Enum.join(offenders, "\n")
  end
end
