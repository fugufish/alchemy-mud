defmodule AlchemyCore.DiceRngNeutralityTest do
  use ExUnit.Case, async: true

  @core Path.expand("..", __DIR__)
  @required [
    "lib/alchemy/dice.ex",
    "lib/alchemy/dice/rng.ex",
    "lib/alchemy_core/action.ex",
    "lib/alchemy_core/action_audit.ex"
  ]
  @forbidden ~r/:rand\s*\.|Enum\.(?:random|shuffle|take_random)\s*\(|Process\.(?:get|put|delete)\s*\(/

  test "dice and roll modules carry RNG state explicitly with no process-global :rand calls" do
    paths =
      @required ++
        Enum.map(
          Path.wildcard(Path.join(@core, "lib/alchemy/dice/**/*.ex")),
          &Path.relative_to(&1, @core)
        ) ++
        Enum.map(
          Path.wildcard(Path.join(@core, "lib/alchemy_core/action/**/*.ex")),
          &Path.relative_to(&1, @core)
        )

    missing = Enum.reject(@required, &File.exists?(Path.join(@core, &1)))
    assert missing == [], "required dice and action sources are missing: #{inspect(missing)}"

    offenders =
      for path <- Enum.uniq(paths),
          {line, number} <-
            File.read!(Path.join(@core, path)) |> String.split("\n") |> Enum.with_index(1),
          Regex.match?(@forbidden, line) do
        "#{path}:#{number}: #{String.trim(line)}"
      end

    assert offenders == [], "global RNG usage found:\n" <> Enum.join(offenders, "\n")
  end
end
