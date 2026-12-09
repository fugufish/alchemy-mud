defmodule AlchemyRuntime.AccountAuthReleaseTest do
  use ExUnit.Case, async: false

  @moduletag timeout: 300_000

  @root Path.expand("../../..", __DIR__)
  @bin Path.join(@root, "_build/prod/rel/alchemy/bin/alchemy")
  @rel Path.join(@root, "_build/prod/rel/alchemy/releases/0.1.0/alchemy.rel")
  @database "alchemy_accounts_release"
  @core_baseline 20_261_204_000_000
  @accounts_version 20_261_209_008_500

  @forbidden [:phoenix, :bandit, :plug, :alchemy_web, :alchemy_telnet, :alchemy_echo]

  @accounts_source ~r{_build/prod/rel/alchemy/lib/alchemy_accounts-[^/]+/priv/repo/migrations\z}

  @eval_expr """
  Application.load(:alchemy_runtime)
  Application.put_env(:alchemy_runtime, :plugins, [:alchemy_accounts])

  call = fn fun ->
    try do
      fun.()
    rescue
      exception -> {:error, {:raised, exception.__struct__}}
    catch
      kind, _ -> {:error, {:caught, kind}}
    end
  end

  plugins = [:alchemy_accounts]
  peer = {127, 0, 0, 1}
  name = "Release_User1"
  password = "releasepw"
  wrong = "wrongpass"
  auth = Module.concat([AlchemyAccounts, Auth])

  blank = fn error ->
    %{
      migrate: error,
      loader: error,
      sources: error,
      migrations: error,
      started: [],
      applications: nil,
      register: error,
      authenticate_ok: error,
      authenticate_bad: error,
      availability: error
    }
  end

  result =
    try do
      migrate = call.(fn -> Alchemy.Release.migrate() end)
      _telemetry = call.(fn -> Application.ensure_all_started(:telemetry) end)

      auth_results =
        call.(fn ->
          case Ecto.Migrator.with_repo(Alchemy.Repo, fn _repo ->
                 %{
                   register:
                     call.(fn ->
                       apply(auth, :register, [%{name: name, password: password}, peer])
                     end),
                   authenticate_ok:
                     call.(fn -> apply(auth, :authenticate, [name, password, peer]) end),
                   authenticate_bad:
                     call.(fn -> apply(auth, :authenticate, [name, wrong, peer]) end),
                   availability: call.(fn -> apply(auth, :availability, [name, peer]) end)
                 }
               end) do
            {:ok, results, _started} -> results
            _other -> :with_repo_failed
          end
        end)

      auth_results =
        case auth_results do
          %{
            register: _,
            authenticate_ok: _,
            authenticate_bad: _,
            availability: _
          } = results ->
            results

          {:error, _} = error ->
            %{
              register: error,
              authenticate_ok: error,
              authenticate_bad: error,
              availability: error
            }

          _other ->
            error = {:error, {:caught, :with_repo}}

            %{
              register: error,
              authenticate_ok: error,
              authenticate_bad: error,
              availability: error
            }
        end

      %{
        migrate: migrate,
        loader: call.(fn -> AlchemyCore.PluginLoader.load(plugins) end),
        sources: call.(fn -> AlchemyCore.Migrator.sources(plugins) end),
        migrations: call.(fn -> Alchemy.Release.migrations() end),
        started: Application.started_applications(),
        applications: Application.spec(:alchemy_accounts, :applications),
        register: auth_results.register,
        authenticate_ok: auth_results.authenticate_ok,
        authenticate_bad: auth_results.authenticate_bad,
        availability: auth_results.availability
      }
    rescue
      exception -> blank.({:error, {:raised, exception.__struct__}})
    catch
      kind, _ -> blank.({:error, {:caught, kind}})
    end

  IO.puts("ACCOUNTS:" <> Base.encode64(:erlang.term_to_binary(result)))
  """

  setup_all do
    db_port = System.get_env("DB_PORT")
    assert db_port not in [nil, ""], "export DB_PORT before mix test"

    mud_port = System.get_env("MUD_PORT")
    assert mud_port not in [nil, ""], "export MUD_PORT before mix test"

    web_port = System.get_env("WEB_PORT")
    assert web_port not in [nil, ""], "export WEB_PORT before mix test"

    repo_config = Application.fetch_env!(:alchemy_core, Alchemy.Repo)
    refuse_remote!(repo_config)
    recreate_database!(repo_config, @database)
    on_exit(fn -> drop_database!(repo_config, @database) end)

    env = [
      {"MIX_ENV", "prod"},
      {"DB_PORT", db_port},
      {"MUD_PORT", mud_port},
      {"WEB_PORT", web_port},
      {"POSTGRES_USER", System.get_env("POSTGRES_USER", "postgres")},
      {"POSTGRES_PASSWORD", System.get_env("POSTGRES_PASSWORD", "postgres")},
      {"POSTGRES_DB", @database},
      {"DB_HOST", System.get_env("DB_HOST")},
      {"RELEASE_NODE", "alchemy_accounts_release_#{db_port}"}
    ]

    {build_output, build_status} =
      System.cmd("mix", ["release", "alchemy", "--overwrite"],
        cd: @root,
        env: env,
        stderr_to_stdout: true
      )

    assert build_status == 0, "mix release failed:\n#{build_output}"
    assert File.exists?(@bin)

    {eval_output, eval_status} =
      System.cmd(@bin, ["eval", @eval_expr], env: env, stderr_to_stdout: true)

    encoded =
      case Regex.run(~r/ACCOUNTS:(\S+)/, eval_output) do
        [line, encoded] ->
          IO.puts(line)
          assert eval_status == 0, eval_output
          encoded

        _ ->
          flunk("release eval did not print ACCOUNTS:\n#{eval_output}")
      end

    result = encoded |> Base.decode64!() |> :erlang.binary_to_term()

    %{modes: application_modes(), result: result, repo_config: repo_config}
  end

  test "alchemy release loads alchemy_accounts", %{modes: modes} do
    assert modes[:alchemy_accounts] == :load
  end

  test "shared migrator applies the accounts migration", %{
    result: result,
    repo_config: repo_config
  } do
    assert {:ok, _} = result.migrate

    assert {:ok, snapshot} = result.loader
    assert :accounts in snapshot.ids

    assert {:ok, sources} = result.sources
    accounts_source = Enum.find(sources, &(&1.owner == :accounts))
    assert accounts_source
    assert accounts_source.path =~ @accounts_source

    assert {:ok, migrations} = result.migrations

    assert Enum.any?(migrations, fn migration ->
             migration.version == @core_baseline and migration.status == :up
           end)

    assert Enum.any?(migrations, fn migration ->
             match?(
               %{version: @accounts_version, owner: :accounts, status: :up},
               migration
             )
           end)

    opts =
      repo_config
      |> Keyword.take([:hostname, :port, :socket_dir, :username, :password])
      |> Keyword.put(:database, @database)

    {:ok, conn} = Postgrex.start_link(opts)

    try do
      assert %{rows: [[table]]} =
               Postgrex.query!(conn, "SELECT to_regclass('accounts')::text", [])

      assert table == "accounts"
    after
      GenServer.stop(conn)
    end
  end

  test "release starts no web, telnet, or echo applications", %{result: result} do
    started = Enum.map(result.started, &elem(&1, 0))
    assert Enum.filter(started, &(&1 in @forbidden)) == []

    applications = result.applications || []
    assert Enum.filter(applications, &(&1 in @forbidden)) == []
  end

  test "auth works through the shared repo", %{result: result} do
    # Results may hold an account, so failures name the outcome shape only.
    assert match?({:ok, _}, result.register), "register: #{shape(result.register)}"

    assert match?({:ok, _}, result.authenticate_ok),
           "authenticate_ok: #{shape(result.authenticate_ok)}"

    assert match?({:error, :invalid_credentials}, result.authenticate_bad),
           "authenticate_bad: #{shape(result.authenticate_bad)}"

    assert result.availability == :taken, "availability: #{shape(result.availability)}"
  end

  defp shape({:error, {kind, module}}) when kind in [:raised, :caught],
    do: "{:error, {#{inspect(kind)}, #{inspect(module)}}}"

  defp shape({:error, reason}) when is_atom(reason), do: "{:error, #{inspect(reason)}}"
  defp shape({:ok, _}), do: "{:ok, _}"
  defp shape(value) when is_atom(value), do: inspect(value)
  defp shape(_), do: "unexpected value (hidden)"

  defp application_modes do
    assert {:ok, [{:release, _name, _erts, apps}]} = :file.consult(String.to_charlist(@rel))
    Map.new(apps, &application_mode/1)
  end

  defp application_mode({app, _vsn, mode}), do: {app, mode}
  defp application_mode({app, _vsn, mode, _included}), do: {app, mode}

  defp refuse_remote!(config) do
    hostname = Keyword.get(config, :hostname)
    socket_dir = Keyword.get(config, :socket_dir)

    local? =
      hostname in ["localhost", "127.0.0.1"] or
        (is_binary(socket_dir) and String.starts_with?(socket_dir, "/"))

    unless local? do
      raise "refusing non-local database host"
    end
  end

  defp recreate_database!(config, database) do
    with_maintenance_conn(config, fn conn ->
      Postgrex.query!(conn, "DROP DATABASE IF EXISTS #{quote_ident(database)} WITH (FORCE)", [])
      Postgrex.query!(conn, "CREATE DATABASE #{quote_ident(database)}", [])
    end)
  end

  defp drop_database!(config, database) do
    with_maintenance_conn(config, fn conn ->
      Postgrex.query!(conn, "DROP DATABASE IF EXISTS #{quote_ident(database)} WITH (FORCE)", [])
    end)
  end

  defp with_maintenance_conn(config, fun) do
    opts =
      config
      |> Keyword.take([:hostname, :port, :socket_dir, :username, :password])
      |> Keyword.put(:database, "postgres")

    {:ok, conn} = Postgrex.start_link(opts)

    try do
      fun.(conn)
    after
      GenServer.stop(conn)
    end
  end

  defp quote_ident(name) do
    if not Regex.match?(~r/^[a-z_][a-z0-9_]*$/, name) do
      raise "refusing database name #{inspect(name)}"
    end

    ~s("#{name}")
  end
end
