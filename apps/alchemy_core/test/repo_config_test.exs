defmodule AlchemyCore.RepoConfigTest do
  # S4: the shared repo uses the DB_PORT from the environment and connects there.
  # S5: with DB_PORT unset, startup fails clearly and no default port is used.
  use ExUnit.Case, async: false

  @root Path.expand("../../..", __DIR__)
  @missing_port "DB_PORT is required and has no default"

  # Modules are resolved at runtime so a missing module is an assertion
  # failure rather than a compile error.
  defp repo, do: Module.concat(["Alchemy", "Repo"])
  defp migrator, do: Module.concat(["Ecto", "Migrator"])

  defp assert_loaded!(module) do
    assert Code.ensure_loaded?(module), "expected #{inspect(module)} to be compiled and loadable"
    module
  end

  describe "Alchemy.Repo" do
    test "is defined in :alchemy_core with otp_app :alchemy_core" do
      repo = assert_loaded!(repo())

      assert Application.get_application(repo) == :alchemy_core
      assert function_exported?(repo, :config, 0)
      assert repo.config()[:otp_app] == :alchemy_core
    end

    test "uses Ecto's default priv/repo migrations directory" do
      repo = assert_loaded!(repo())
      migrator = assert_loaded!(migrator())

      assert migrator.migrations_path(repo) ==
               Application.app_dir(:alchemy_core, "priv/repo/migrations")

      assert File.dir?(Path.join(@root, "apps/alchemy_core/priv/repo/migrations")),
             "expected the committed source directory apps/alchemy_core/priv/repo/migrations"

      refute Keyword.has_key?(repo.config(), :priv)
      refute Keyword.has_key?(Application.get_env(:alchemy_core, repo, []), :priv)
    end
  end

  describe "DB_PORT set (S4)" do
    test "repo is configured with DB_PORT and connects there" do
      raw = System.get_env("DB_PORT")

      assert raw not in [nil, ""],
             "export DB_PORT (set -a; . ./.env.worktree; set +a) before mix test"

      port = String.to_integer(raw)
      repo = assert_loaded!(repo())

      assert repo.config()[:port] == port
      :ok = Ecto.Adapters.SQL.Sandbox.checkout(repo)
      assert %{rows: [[1]]} = repo.query!("SELECT 1")
    end
  end

  describe "source scan" do
    @scan_globs [
      "mix.exs",
      "compose.yaml",
      "config/**/*.exs",
      "bin/**/*",
      "rel/**/*",
      "apps/*/mix.exs",
      "apps/*/lib/**/*.{ex,exs}",
      "apps/*/priv/**/*.{ex,exs}",
      "apps/*/config/**/*.exs"
    ]

    @db_port_defaults [
      ~r/get_env\(\s*"DB_PORT"\s*,/,
      ~r/"DB_PORT"\s*\)\s*\|\|/,
      ~r/\$\{DB_PORT:?[-=+]/
    ]

    @compose_mapping ~r/127\.0\.0\.1:\$\{DB_PORT:\?DB_PORT is required and has no default\}:5432/

    @explicit_migrator_paths [
      ~r/Ecto\.Migrator\.run\(\s*[^,]+,\s*(["\[]|~|Path\.|Application\.app_dir)/,
      ~r/Ecto\.Migrator\.with_repo\([^)]*priv/,
      ~r/\bpriv:\s*"/
    ]

    defp scanned_lines do
      @scan_globs
      |> Enum.flat_map(&Path.wildcard(Path.join(@root, &1)))
      |> Enum.uniq()
      |> Enum.filter(&File.regular?/1)
      |> Enum.flat_map(fn path ->
        rel = Path.relative_to(path, @root)

        path
        |> File.read!()
        |> String.split("\n")
        |> Enum.with_index(1)
        |> Enum.map(fn {line, n} -> {rel, n, line} end)
      end)
    end

    test "covers the runtime config and compose file" do
      assert File.regular?(Path.join(@root, "config/runtime.exs"))
      assert File.regular?(Path.join(@root, "compose.yaml"))
    end

    test "has no DB_PORT default" do
      offenders =
        for {file, n, line} <- scanned_lines(),
            Enum.any?(@db_port_defaults, &Regex.match?(&1, line)),
            do: "#{file}:#{n}: #{line}"

      assert offenders == []
      assert File.regular?(Path.join(@root, "config/runtime.exs"))
    end

    test "has no 5432 outside the single compose port mapping" do
      lines = scanned_lines()

      offenders =
        for {file, n, line} <- lines,
            String.contains?(line, "5432"),
            not (file == "compose.yaml" and Regex.match?(@compose_mapping, line)),
            do: "#{file}:#{n}: #{line}"

      assert offenders == []

      mappings =
        for {"compose.yaml", _n, line} <- lines, Regex.match?(@compose_mapping, line), do: line

      assert length(mappings) == 1,
             "expected exactly one compose mapping 127.0.0.1:${DB_PORT:?...}:5432"
    end

    test "passes no explicit Ecto.Migrator path and sets no :priv" do
      offenders =
        for {file, n, line} <- scanned_lines(),
            Enum.any?(@explicit_migrator_paths, &Regex.match?(&1, line)),
            do: "#{file}:#{n}: #{line}"

      assert offenders == []
      assert File.regular?(Path.join(@root, "apps/alchemy_core/lib/alchemy/repo.ex"))
    end
  end

  describe "DB_PORT unset (S5)" do
    @tag timeout: 180_000
    test "starting the repo fails with a clear missing-DB_PORT error" do
      {output, status} =
        System.cmd("mix", ["run", "-e", "IO.puts(:booted)"],
          cd: @root,
          env: [{"DB_PORT", nil}, {"MIX_ENV", "test"}],
          stderr_to_stdout: true
        )

      assert status != 0, "expected a non-zero exit with DB_PORT unset, got:\n#{output}"
      assert output =~ @missing_port
      refute output =~ "booted"
    end
  end
end
