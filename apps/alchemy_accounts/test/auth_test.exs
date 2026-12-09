defmodule AlchemyAccounts.AuthTest do
  use ExUnit.Case, async: true

  import AlchemyAccounts.AccountFixtures,
    only: [assert_safe: 2, assert_safe: 3, call_safely: 2, check!: 2]

  alias AlchemyAccounts.AccountFixtures

  # Checks on anything that could hold a password (Auth results and their
  # fields, stored rows, changesets, telemetry metadata, exceptions) use
  # assert_safe or check!, which fail with a fixed message and never render
  # values. Plain assert is kept for counts, byte sizes and other values that
  # cannot carry a secret.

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

      assert_safe({:ok, _}, register(%{name: "dup_name", password: password}, @peer))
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
        assert_safe(
          {:error, ^reason},
          register(%{name: name, password: password}, @peer),
          "register(#{inspect(name)}) did not return {:error, #{inspect(reason)}}"
        )

        assert account_count() == 1
      end

      password_cases = [
        {"7-byte ASCII", AccountFixtures.bytes_password(7), 7},
        {"129-byte ASCII", AccountFixtures.bytes_password(129), 129},
        {"7-byte multibyte", AccountFixtures.multibyte_password(7), 7},
        {"129-byte multibyte", AccountFixtures.multibyte_password(129), 129}
      ]

      for {label, rejected, size} <- password_cases do
        assert byte_size(rejected) == size

        assert_safe(
          {:error, :invalid_password},
          register(%{name: AccountFixtures.unique_name(), password: rejected}, @peer),
          "#{label} password was not rejected with :invalid_password"
        )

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

        {:ok, account} =
          assert_safe(
            {:ok, _},
            register(%{name: name, password: password}, @peer),
            "register(#{inspect(name)}) did not return {:ok, _}"
          )

        check!(account.name == String.downcase(name), "account name is not canonical")
        assert account_count() == count + 1
        count + 1
      end)
    end

    # U+212A KELVIN SIGN downcases to ASCII "k", so it must be rejected
    # before downcasing.
    test "rejects non-ASCII names that downcase into ASCII" do
      password = AccountFixtures.bytes_password(8)
      kelvin = "K"

      for name <- [kelvin <> "ey_name", "name_" <> kelvin] do
        check!(String.downcase(name) =~ ~r/\A[a-z0-9_]+\z/, "name does not downcase to ASCII")

        assert_safe(
          {:error, :invalid_name},
          register(%{name: name, password: password}, @peer),
          "register(#{inspect(name)}) did not return {:error, :invalid_name}"
        )

        assert account_count() == 0
      end
    end

    test "a non-ASCII alias of an existing name is invalid for authenticate and availability" do
      suffix = String.slice(AccountFixtures.unique_name(), 1, 8)
      password = AccountFixtures.bytes_password(10)
      assert_safe({:ok, _}, register(%{name: "k" <> suffix, password: password}, @peer))

      alias_name = "K" <> suffix

      assert_safe(
        {:error, :invalid_credentials},
        authenticate(alias_name, password, @peer, hasher: AlchemyAccounts.SpyHasher),
        "authenticate with a Kelvin-sign alias did not return :invalid_credentials"
      )

      assert_received {:hasher_called, :no_user_verify}
      refute_received {:hasher_called, :verify}

      assert_safe(
        {:error, :invalid_name},
        availability(alias_name, @peer, hasher: AlchemyAccounts.SpyHasher),
        "availability with a Kelvin-sign alias did not return {:error, :invalid_name}"
      )

      refute_received {:hasher_called, :no_user_verify}
    end
  end

  describe "unknown-name hasher ordering (S3)" do
    test "unknown authenticate and availability call no_user_verify and store nothing" do
      dummy = "Canary-Pw-" <> AccountFixtures.unique_name()
      check!(String.match?(dummy, ~r/\A[[:ascii:]]+\z/), "dummy password is not ASCII")
      assert byte_size(dummy) in 8..128

      unknown = "nobody_" <> String.slice(AccountFixtures.unique_name(), 1, 8)
      hasher = AlchemyAccounts.SpyHasher

      assert_safe(
        {:error, :invalid_credentials},
        authenticate(unknown, dummy, @peer, hasher: hasher)
      )

      assert_received {:hasher_called, :no_user_verify}

      assert_safe(:available, availability(unknown, @peer, hasher: hasher))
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

      assert_safe(
        {:error, :invalid_credentials},
        authenticate("bad name", dummy, @peer, hasher: AlchemyAccounts.SpyHasher)
      )

      assert_received {:hasher_called, :no_user_verify}
    end

    test "a known name with the wrong password verifies and does not run no_user_verify" do
      name = AccountFixtures.unique_name()
      password = AccountFixtures.bytes_password(10)
      wrong = AccountFixtures.bytes_password(11)
      assert byte_size(password) == 10
      assert byte_size(wrong) == 11

      assert_safe({:ok, _}, register(%{name: name, password: password}, @peer))

      assert_safe(
        {:error, :invalid_credentials},
        authenticate(name, wrong, @peer, hasher: AlchemyAccounts.SpyHasher)
      )

      assert_received {:hasher_called, :verify}
      refute_received {:hasher_called, :no_user_verify}
    end

    test "availability of a taken name returns taken" do
      name = AccountFixtures.unique_name()
      password = AccountFixtures.bytes_password(8)

      assert_safe({:ok, _}, register(%{name: name, password: password}, @peer))
      assert_safe(:taken, availability(name, @peer, hasher: AlchemyAccounts.SpyHasher))
      refute_received {:hasher_called, :no_user_verify}
    end

    test "inspect hides the password on the account and the registration changeset" do
      name = AccountFixtures.unique_name()
      password = AccountFixtures.bytes_password(12)
      assert byte_size(password) == 12

      {:ok, account} =
        assert_safe({:ok, _}, register(%{name: name, password: password}, @peer))

      check!(
        not String.contains?(inspect(account), password),
        "inspect(account) shows the password"
      )

      account_module = Module.concat([AlchemyAccounts, Account])

      changeset =
        call_safely("Account.registration_changeset", fn ->
          apply(account_module, :registration_changeset, [
            struct!(account_module),
            %{name: name, password: password}
          ])
        end)

      inspected = inspect(changeset)
      check!(not String.contains?(inspected, password), "inspect(changeset) shows the password")
      check!(String.contains?(inspected, "**redacted**"), "inspect(changeset) is not redacted")
    end
  end

  describe "email (S4)" do
    test "stores null emails and rejects a duplicate email" do
      password = AccountFixtures.bytes_password(8)
      omitted = AccountFixtures.unique_name()
      explicit_nil = AccountFixtures.unique_name()

      assert_safe({:ok, _}, register(%{name: omitted, password: password}, @peer))

      assert_safe(
        {:ok, _},
        register(%{name: explicit_nil, password: password, email: nil}, @peer)
      )

      check!(is_nil(email_for(omitted)), "omitted email was not stored as NULL")
      check!(is_nil(email_for(explicit_nil)), "nil email was not stored as NULL")
      assert account_count() == 2

      email = "a@example.test"
      first = AccountFixtures.unique_name()
      second = AccountFixtures.unique_name()

      assert_safe({:ok, _}, register(%{name: first, password: password, email: email}, @peer))
      count = account_count()

      assert_safe(
        {:error, :email_taken},
        register(%{name: second, password: password, email: email}, @peer)
      )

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

      assert_safe({:ok, _}, register(%{name: name, password: password}, ipv4))
      register_meta = received_event!(:register, password)
      check!(register_meta.peer == ipv4, "register metadata peer is not the IPv4 peer")
      check!(register_meta.outcome == :ok, "register metadata outcome is not :ok")

      assert_safe({:ok, _}, authenticate(String.upcase(name), password, ipv6))
      auth_meta = received_event!(:authenticate, password)
      check!(auth_meta.peer == ipv6, "authenticate metadata peer is not the IPv6 peer")

      assert_safe(:taken, availability(name, nil))
      availability_meta = received_event!(:availability, password)
      check!(is_nil(availability_meta.peer), "availability metadata peer is not nil")
    end

    test "a string peer raises from validate_peer! without exposing the password" do
      password = AccountFixtures.bytes_password(8)
      name = AccountFixtures.unique_name()

      # Called directly, not through call_safely, so the FunctionClauseError
      # reaches the rescue below.
      try do
        apply(auth(), :authenticate, [name, password, "10.0.0.1"])
        flunk("expected FunctionClauseError")
      rescue
        exception in FunctionClauseError ->
          assert exception.function == :validate_peer!

          check!(
            not String.contains?(inspect(exception.args), password),
            "FunctionClauseError args contain the password"
          )

          check!(
            not String.contains?(Exception.format(:error, exception, __STACKTRACE__), password),
            "formatted FunctionClauseError contains the password"
          )

        exception in ExUnit.AssertionError ->
          reraise exception, __STACKTRACE__

        exception ->
          flunk("expected FunctionClauseError, got #{inspect(exception.__struct__)}")
      end
    end
  end

  defp assert_registered_canonical(password) do
    assert account_count() == 0

    {:ok, account} =
      assert_safe({:ok, _}, register(%{name: "Mixed_Case1", password: password}, @peer))

    check!(account.name == "mixed_case1", "returned account name is not canonical")
    check!(is_nil(account.password), "returned account retains the password")
    assert account_count() == 1

    %{rows: [[_, hash]]} =
      assert_safe(
        %{rows: [["mixed_case1", _]]},
        Alchemy.Repo.query!("SELECT name, password_hash FROM accounts", []),
        "stored row does not have the canonical name and a hash"
      )

    check!(is_binary(hash), "stored password_hash is not a string")
    check!(not String.contains?(hash, password), "stored hash contains the password")

    # The hash holds no password (checked above), so it can be printed from here on.
    assert ["", "argon2id", "v=19", params, _salt, _digest] = String.split(hash, "$")
    assert params == @hash_params

    id = account.id

    assert_safe(
      {:ok, %{id: ^id}},
      authenticate("MIXED_CASE1", password, @peer),
      "authenticate with the right password did not return the account"
    )

    wrong = AccountFixtures.bytes_password(9)
    assert byte_size(wrong) == 9

    assert_safe(
      {:error, :invalid_credentials},
      authenticate("MIXED_CASE1", wrong, @peer),
      "authenticate with the wrong password did not return :invalid_credentials"
    )
  end

  defp register(attrs, peer, opts \\ []), do: call_auth(:register, [attrs, peer], opts)

  defp authenticate(name, password, peer, opts \\ []),
    do: call_auth(:authenticate, [name, password, peer], opts)

  defp availability(name, peer, opts \\ []), do: call_auth(:availability, [name, peer], opts)

  defp call_auth(fun, base, opts) do
    args = if opts == [], do: base, else: base ++ [opts]
    call_safely("Auth.#{fun}", fn -> apply(auth(), fun, args) end)
  end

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

  # Receives one telemetry event without letting a failure print the mailbox,
  # and checks its metadata holds no secret before returning it.
  defp received_event!(op, secret) do
    event = [:alchemy_accounts, :auth, op]

    receive do
      {:auth_event, ^event, metadata} ->
        Enum.each(metadata, fn {key, value} ->
          if value == secret or (is_binary(value) and String.contains?(value, secret)) do
            flunk("#{op} telemetry metadata #{inspect(key)} contains the password")
          end
        end)

        metadata
    after
      0 -> flunk("no #{op} telemetry event received")
    end
  end
end
