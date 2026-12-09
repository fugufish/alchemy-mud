defmodule AlchemyAccounts.AuthLoggingTest do
  # The logger primary level is global, so this module cannot run async.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  import AlchemyAccounts.AccountFixtures,
    only: [assert_safe: 2, assert_safe: 3, call_safely: 2, check!: 2]

  alias AlchemyAccounts.AccountFixtures

  @peer {127, 0, 0, 1}

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Alchemy.Repo)

    # Logger.put_process_level/2 cannot go below the primary level.
    level = Logger.level()
    Logger.configure(level: :debug)
    on_exit(fn -> Logger.configure(level: level) end)

    :ok
  end

  test "debug logs include query markers and exclude passwords" do
    password = "Reg-" <> AccountFixtures.bytes_password(8)
    dummy = "Canary-Pw-" <> AccountFixtures.unique_name()
    unknown = "nobody_" <> String.slice(AccountFixtures.unique_name(), 1, 8)
    assert byte_size(password) in 8..128
    assert byte_size(dummy) in 8..128

    log =
      capture_log([level: :debug], fn ->
        assert_safe(
          {:ok, _},
          register(%{name: AccountFixtures.unique_name(), password: password}, @peer),
          "register did not return {:ok, _}"
        )

        assert_safe(
          {:error, :invalid_credentials},
          authenticate(unknown, dummy, @peer),
          "unknown authenticate did not return :invalid_credentials"
        )

        assert_safe(:available, availability(unknown, @peer), "availability not :available")
      end)

    # Secret checks come first. No assertion below prints the log.
    check!(not String.contains?(log, dummy), "log contains the unknown-name password")
    check!(not String.contains?(log, password), "log contains the registered password")

    check!(String.contains?(log, "FROM \"accounts\""), "log is missing the SELECT query")
    check!(String.contains?(log, "INSERT INTO \"accounts\""), "log is missing the INSERT query")
    check!(String.contains?(log, unknown), "log is missing the canonical unknown name")
  end

  defp register(attrs, peer), do: auth(:register, [attrs, peer])
  defp authenticate(name, password, peer), do: auth(:authenticate, [name, password, peer])
  defp availability(name, peer), do: auth(:availability, [name, peer])

  defp auth(fun, args) do
    call_safely("Auth.#{fun}", fn ->
      apply(Module.concat([AlchemyAccounts, Auth]), fun, args)
    end)
  end
end
