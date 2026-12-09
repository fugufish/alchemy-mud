defmodule AlchemyAccounts.AuthLoggingTest do
  # The logger primary level is global, so this module cannot run async.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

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
    assert String.contains?(unknown, "nobody_")

    log =
      capture_log([level: :debug], fn ->
        assert {:ok, _} =
                 register(%{name: AccountFixtures.unique_name(), password: password}, @peer)

        assert {:error, :invalid_credentials} = authenticate(unknown, dummy, @peer)
        assert :available = availability(unknown, @peer)
      end)

    assert log =~ "FROM \"accounts\""
    assert log =~ "INSERT INTO \"accounts\""
    assert log =~ unknown
    refute_secret(log, dummy)
    refute_secret(log, password)
  end

  defp register(attrs, peer) do
    apply(Module.concat([AlchemyAccounts, Auth]), :register, [attrs, peer])
  end

  defp authenticate(name, password, peer) do
    apply(Module.concat([AlchemyAccounts, Auth]), :authenticate, [name, password, peer])
  end

  defp availability(name, peer) do
    apply(Module.concat([AlchemyAccounts, Auth]), :availability, [name, peer])
  end

  defp refute_secret(text, secret) do
    if String.contains?(text, secret) do
      flunk("log contains a secret")
    else
      :ok
    end
  end
end
