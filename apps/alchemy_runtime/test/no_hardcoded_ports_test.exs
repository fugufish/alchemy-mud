defmodule AlchemyRuntime.NoHardcodedPortsTest do
  # S12: config/runtime.exs and release_smoke_test.exs read WEB_PORT,
  # MUD_PORT, and DB_PORT with no numeric fallback. WEB_BIND's string
  # default, the 1..65_535 validation range, and timeouts are not flagged.
  # The scanner follows each System.get_env occurrence across lines, up to
  # the next top-level assignment, so a fallback on a later line or inside
  # a case/cond branch is still caught.
  use ExUnit.Case, async: true

  @root Path.expand("../../..", __DIR__)

  @scan_paths [
    Path.join(@root, "config/runtime.exs"),
    Path.join(@root, "apps/alchemy_runtime/test/release_smoke_test.exs")
  ]

  @get_env_regex ~r/System\.get_env\(\s*"(?:WEB_PORT|MUD_PORT|DB_PORT)"/
  @two_arg_regex ~r/System\.get_env\(\s*"(?:WEB_PORT|MUD_PORT|DB_PORT)"\s*,/
  @or_fallback_regex ~r/\|\|\s*\d+/
  @bare_int_branch_regex ~r/->\s*\d+\s*$/
  @top_level_regex ~r/^[A-Za-z_][A-Za-z0-9_!?]*\s*=|^config\s/

  defp block_lines(indexed, start_idx) do
    {_before, [first | rest]} = Enum.split(indexed, start_idx)

    following =
      Enum.take_while(rest, fn {line, _idx} -> not Regex.match?(@top_level_regex, line) end)

    [first | following]
  end

  defp line_offense(line) do
    trimmed = String.trim_trailing(line)

    cond do
      Regex.match?(@two_arg_regex, line) -> "System.get_env/2 fallback"
      Regex.match?(@or_fallback_regex, line) -> "|| integer fallback"
      Regex.match?(@bare_int_branch_regex, trimmed) -> "bare integer branch"
      true -> nil
    end
  end

  defp scan(text) do
    indexed = text |> String.split("\n") |> Enum.with_index(0)

    indexed
    |> Enum.filter(fn {line, _idx} -> Regex.match?(@get_env_regex, line) end)
    |> Enum.flat_map(fn {_line, start_idx} ->
      indexed
      |> block_lines(start_idx)
      |> Enum.flat_map(fn {line, idx} ->
        case line_offense(line) do
          nil -> []
          reason -> [{idx + 1, reason}]
        end
      end)
    end)
    |> Enum.uniq()
  end

  test "no hardcoded numeric fallback for WEB_PORT, MUD_PORT, or DB_PORT" do
    offenders =
      @scan_paths
      |> Enum.flat_map(fn path ->
        rel = Path.relative_to(path, @root)

        path
        |> File.read!()
        |> scan()
        |> Enum.map(fn {line, reason} -> "#{rel}:#{line}: #{reason}" end)
      end)

    assert offenders == [], "found a hardcoded port fallback:\n" <> Enum.join(offenders, "\n")
  end

  describe "scanner self-check" do
    test "flags a fallback introduced on a line after the get_env call" do
      fixture = """
      mud_port =
        case System.get_env("MUD_PORT") do
          value -> value
        end
        || 4000
      """

      assert scan(fixture) != []
    end

    test "flags a bare integer case branch" do
      fixture = """
      web_port =
        case System.get_env("WEB_PORT") do
          nil -> 4000
          value -> value
        end
      """

      assert scan(fixture) != []
    end

    test "does not flag the current config/runtime.exs shape" do
      assert scan(File.read!(Path.join(@root, "config/runtime.exs"))) == []
    end
  end
end
