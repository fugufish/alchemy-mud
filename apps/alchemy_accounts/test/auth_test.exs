defmodule AlchemyAccounts.AuthTest do
  use ExUnit.Case, async: true

  alias AlchemyAccounts.AccountFixtures

  @peer {127, 0, 0, 1}
  @hash_params "m=32768,t=2,p=1"

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Alchemy.Repo)
    :ok
  end

  describe "registration and authentication (S1)" do
    test "registers an 8-byte password under the canonical name" do
      password = "pässwd1"
      assert byte_size(password) == 8
      assert_registered_canonical(password)
    end

    test "registers a 128-byte password under the canonical name" do
      password = AccountFixtures.bytes_password(128)
      assert byte_size(password) == 128
      assert_registered_canonical(password)
    end
  end

  describe "rejected registration (S2)" do
    test "rejects duplicate and invalid input without inserting a row" do
      password = AccountFixtures.bytes_password(8)
      assert byte_size(password) == 8

      assert {:ok, _} = register(%{name: "dup_name", password: password}, @peer)
      assert account_count() == 1

      name_cases = [
        {"DUP_NAME", :name_taken},
        {"ab", :invalid_name},
        {String.duplicate("a", 21), :invalid_name},
        {"bad-name", :invalid_name},
        {"bad name", :invalid_name},
        {"náme", :invalid_name},
        {"", :invalid_name}
      ]

      for {name, reason} <- name_cases do
        assert {:error, ^reason} = register(%{name: name, password: password}, @peer)
        assert account_count() == 1
      end

      password_cases = [
        AccountFixtures.bytes_password(7),
        AccountFixtures.bytes_password(129),
        AccountFixtures.multibyte_password(7),
        AccountFixtures.multibyte_password(129)
      ]

      expected_sizes = [7, 129, 7, 129]

      for {rejected, size} <- Enum.zip(password_cases, expected_sizes) do
        assert byte_size(rejected) == size

        assert {:error, :invalid_password} =
                 register(%{name: AccountFixtures.unique_name(), password: rejected}, @peer)

        assert account_count() == 1
      end
    end

    test "accepts boundary names and multibyte passwords, one row each" do
      ascii = AccountFixtures.bytes_password(8)
      multibyte_8 = AccountFixtures.multibyte_password(8)
      multibyte_128 = AccountFixtures.multibyte_password(128)
      assert byte_size(multibyte_8) == 8
      assert String.length(multibyte_8) != byte_size(multibyte_8)
      assert byte_size(multibyte_128) == 128
      assert String.length(multibyte_128) != byte_size(multibyte_128)

      cases = [
        {"abc", ascii},
        {String.duplicate("b", 20), ascii},
        {AccountFixtures.unique_name(), multibyte_8},
        {AccountFixtures.unique_name(), multibyte_128}
      ]

      Enum.reduce(cases, 0, fn {name, password}, count ->
        assert account_count() == count
        assert {:ok, account} = register(%{name: name, password: password}, @peer)
        assert account.name == String.downcase(name)
        assert account_count() == count + 1
        count + 1
      end)
    end
  end

  describe "unknown-name hasher ordering (S3)" do
    test "unknown authenticate and availability call no_user_verify and store nothing" do
      dummy = "Canary-Pw-" <> AccountFixtures.unique_name()
      assert dummy =~ ~r/\A[[:ascii:]]+\z/
      assert byte_size(dummy) in 8..128

      unknown = "nobody_" <> String.slice(AccountFixtures.unique_name(), 1, 8)
      hasher = AlchemyAccounts.SpyHasher

      assert {:error, :invalid_credentials} =
               authenticate(unknown, dummy, @peer, hasher: hasher)

      assert_received {:hasher_called, :no_user_verify}

      assert :available = availability(unknown, @peer, hasher: hasher)
      assert_received {:hasher_called, :no_user_verify}

      assert %{rows: [[0]]} =
               Alchemy.Repo.query!(
                 """
                 SELECT count(*) FROM accounts
                 WHERE name = $1 OR email = $1 OR password_hash LIKE '%' || $1 || '%'
                 """,
                 [dummy]
               )
    end

    test "an invalid name still runs no_user_verify before authenticate fails" do
      dummy = "Canary-Pw-" <> AccountFixtures.unique_name()
      assert byte_size(dummy) in 8..128

      assert {:error, :invalid_credentials} =
               authenticate("bad name", dummy, @peer, hasher: AlchemyAccounts.SpyHasher)

      assert_received {:hasher_called, :no_user_verify}
    end

    test "a known name with the wrong password verifies and does not run no_user_verify" do
      name = AccountFixtures.unique_name()
      password = AccountFixtures.bytes_password(10)
      wrong = AccountFixtures.bytes_password(11)
      assert byte_size(password) == 10
      assert byte_size(wrong) == 11

      assert {:ok, _} = register(%{name: name, password: password}, @peer)

      assert {:error, :invalid_credentials} =
               authenticate(name, wrong, @peer, hasher: AlchemyAccounts.SpyHasher)

      assert_received {:hasher_called, :verify}
      refute_received {:hasher_called, :no_user_verify}
    end

    test "availability of a taken name returns taken" do
      name = AccountFixtures.unique_name()
      password = AccountFixtures.bytes_password(8)

      assert {:ok, _} = register(%{name: name, password: password}, @peer)
      assert :taken = availability(name, @peer, hasher: AlchemyAccounts.SpyHasher)
      refute_received {:hasher_called, :no_user_verify}
    end

    test "inspect hides the password on the account and the registration changeset" do
      name = AccountFixtures.unique_name()
      password = AccountFixtures.bytes_password(12)
      assert byte_size(password) == 12

      assert {:ok, account} = register(%{name: name, password: password}, @peer)
      refute_secret(inspect(account), password)

      account_module = Module.concat([AlchemyAccounts, Account])

      changeset =
        apply(account_module, :registration_changeset, [
          struct!(account_module),
          %{name: name, password: password}
        ])

      inspected = inspect(changeset)
      assert String.contains?(inspected, "**redacted**")
      refute_secret(inspected, password)
    end
  end

  describe "email (S4)" do
    test "stores null emails and rejects a duplicate email" do
      password = AccountFixtures.bytes_password(8)
      omitted = AccountFixtures.unique_name()
      explicit_nil = AccountFixtures.unique_name()

      assert {:ok, _} = register(%{name: omitted, password: password}, @peer)

      assert {:ok, _} =
               register(%{name: explicit_nil, password: password, email: nil}, @peer)

      assert email_for(omitted) == nil
      assert email_for(explicit_nil) == nil
      assert account_count() == 2

      email = "a@example.test"
      first = AccountFixtures.unique_name()
      second = AccountFixtures.unique_name()

      assert {:ok, _} = register(%{name: first, password: password, email: email}, @peer)
      count = account_count()

      assert {:error, :email_taken} =
               register(%{name: second, password: password, email: email}, @peer)

      assert account_count() == count
    end
  end

  describe "peer telemetry (S6)" do
    test "forwards IPv4, IPv6, and nil peers without opening a socket" do
      password = AccountFixtures.bytes_password(8)
      name = AccountFixtures.unique_name()
      ipv4 = {203, 0, 113, 7}
      ipv6 = {0x2001, 0xDB8, 0, 0, 0, 0, 0, 1}
      parent = self()
      handler = {__MODULE__, make_ref()}

      :ok =
        :telemetry.attach_many(
          handler,
          [
            [:alchemy_accounts, :auth, :register],
            [:alchemy_accounts, :auth, :authenticate],
            [:alchemy_accounts, :auth, :availability]
          ],
          fn event, _measurements, metadata, pid ->
            send(pid, {:auth_event, event, metadata})
          end,
          parent
        )

      on_exit(fn -> :telemetry.detach(handler) end)

      assert {:ok, _} = register(%{name: name, password: password}, ipv4)
      assert_received {:auth_event, [:alchemy_accounts, :auth, :register], register_meta}
      assert register_meta.peer == ipv4
      assert register_meta.outcome == :ok
      refute_metadata_secret(register_meta, password)

      assert {:ok, _} = authenticate(String.upcase(name), password, ipv6)
      assert_received {:auth_event, [:alchemy_accounts, :auth, :authenticate], auth_meta}
      assert auth_meta.peer == ipv6
      refute_metadata_secret(auth_meta, password)

      assert :taken = availability(name, nil)
      assert_received {:auth_event, [:alchemy_accounts, :auth, :availability], availability_meta}
      assert availability_meta.peer == nil
      refute_metadata_secret(availability_meta, password)
    end

    test "a string peer raises from validate_peer! without exposing the password" do
      password = AccountFixtures.bytes_password(8)
      name = AccountFixtures.unique_name()

      try do
        authenticate(name, password, "10.0.0.1")
        flunk("expected FunctionClauseError")
      rescue
        exception in FunctionClauseError ->
          assert exception.function == :validate_peer!
          refute_secret(inspect(exception.args), password)
          refute_secret(Exception.format(:error, exception, __STACKTRACE__), password)
      end
    end
  end

  defp assert_registered_canonical(password) do
    assert account_count() == 0

    assert {:ok, account} = register(%{name: "Mixed_Case1", password: password}, @peer)
    assert account.name == "mixed_case1"
    assert account.password == nil
    assert account_count() == 1

    assert %{rows: [["mixed_case1", hash]]} =
             Alchemy.Repo.query!("SELECT name, password_hash FROM accounts", [])

    assert ["", "argon2id", "v=19", params, _salt, _digest] = String.split(hash, "$")
    assert params == @hash_params

    id = account.id
    assert {:ok, %{id: ^id}} = authenticate("MIXED_CASE1", password, @peer)

    wrong = AccountFixtures.bytes_password(9)
    assert byte_size(wrong) == 9
    assert {:error, :invalid_credentials} = authenticate("MIXED_CASE1", wrong, @peer)
  end

  defp register(attrs, peer, opts \\ []) do
    apply(auth(), :register, args(opts, [attrs, peer]))
  end

  defp authenticate(name, password, peer, opts \\ []) do
    apply(auth(), :authenticate, args(opts, [name, password, peer]))
  end

  defp availability(name, peer, opts \\ []) do
    apply(auth(), :availability, args(opts, [name, peer]))
  end

  defp args([], base), do: base
  defp args(opts, base), do: base ++ [opts]

  defp auth, do: Module.concat([AlchemyAccounts, Auth])

  defp account_count do
    %{rows: [[count]]} = Alchemy.Repo.query!("SELECT count(*) FROM accounts", [])
    count
  end

  defp email_for(name) do
    %{rows: [[email]]} =
      Alchemy.Repo.query!("SELECT email FROM accounts WHERE name = $1", [name])

    email
  end

  defp refute_metadata_secret(metadata, secret) do
    Enum.each(metadata, fn {_key, value} ->
      if value == secret or (is_binary(value) and String.contains?(value, secret)) do
        flunk("telemetry metadata contains a secret")
      end
    end)
  end

  defp refute_secret(text, secret) when is_binary(text) and is_binary(secret) do
    if String.contains?(text, secret) do
      flunk("value contains a secret")
    else
      :ok
    end
  end
end
