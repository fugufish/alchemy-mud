defmodule AlchemyCore.RulesetNeutralityTest do
  @moduledoc """
  The core ruleset and content contracts stay game-neutral.

  Scans required core sources and any other core module declaring
  `@behaviour Alchemy.Ruleset`. Each required path must exist, so the test
  cannot pass before the contracts are written. Config, tests, docs, and
  plugin code are outside this source scan.
  """
  use ExUnit.Case, async: true

  @core Path.expand("..", __DIR__)

  @required [
    "lib/alchemy/ruleset.ex",
    "lib/alchemy/ruleset/resolution.ex",
    "lib/alchemy/ruleset/error.ex",
    "lib/alchemy_core/ruleset.ex",
    "lib/alchemy/content.ex",
    "lib/alchemy_core/content_compatibility.ex",
    "lib/alchemy_core/content_registry.ex"
  ]

  # Open Legend attribute, defense, boon, bane, and feat vocabulary, plus the
  # game's name. Generic words that also name core concepts (resolve, will,
  # creation, energy, movement, ...) are left out to avoid false positives.
  @forbidden ~r/\b(open[ _]?legend|legend[ _]points?|agility|fortitude|perception|deception|persuasion|alteration|entropy|prescience|toughness|influence|protection|boons?|banes?|feats?)\b/i

  test "core ruleset and content sources contain no Open Legend formulas" do
    missing = Enum.reject(@required, &File.exists?(Path.join(@core, &1)))
    assert missing == [], "required core sources are missing: #{inspect(missing)}"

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
           "Open Legend terms found in core sources:\n" <> Enum.join(offenders, "\n")

    for path <- @required do
      refute File.read!(Path.join(@core, path)) =~ "Alchemy" <> "OpenLegend",
             "core file #{path} couples to an Open Legend module"
    end
  end
end
