defmodule AlchemyEcho.DocsTest do
  use ExUnit.Case, async: true

  @echo Module.concat([AlchemyEcho])

  test "S12 moduledoc and READMEs describe suppress and restore around a password" do
    moduledoc = moduledoc(@echo)
    app_readme = read_text(Path.expand("../README.md", __DIR__))
    root_readme = read_text(Path.expand("../../../README.md", __DIR__))

    assert flow?(moduledoc), docs_failure("AlchemyEcho moduledoc", moduledoc)
    assert flow?(app_readme), docs_failure("apps/alchemy_echo/README.md", app_readme)
    assert flow?(root_readme), docs_failure("README.md", root_readme)
  end

  defp moduledoc(module) do
    case Code.fetch_docs(module) do
      {:docs_v1, _, _, _, %{"en" => text}, _, _} when is_binary(text) -> text
      other -> {:missing, other}
    end
  end

  defp read_text(path) do
    case File.read(path) do
      {:ok, text} -> text
      {:error, reason} -> {:missing, {path, reason}}
    end
  end

  # One passage (blank-line separated) must name both calls in a password
  # or login context; mentions scattered across the file do not count.
  defp flow?(text) when is_binary(text) do
    text
    |> String.split(~r/\n\s*\n/)
    |> Enum.any?(fn passage ->
      down = String.downcase(passage)

      String.contains?(down, "suppress/1") and String.contains?(down, "restore/1") and
        (String.contains?(down, "password") or String.contains?(down, "login"))
    end)
  end

  defp flow?(_other), do: false

  defp docs_failure(label, value) do
    "#{label} has no single passage naming suppress/1 and restore/1 in a password or login flow: #{inspect(value)}"
  end
end
