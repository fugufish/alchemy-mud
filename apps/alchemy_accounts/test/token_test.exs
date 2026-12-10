defmodule AlchemyAccounts.TokenTest do
  use ExUnit.Case, async: false

  @token Module.concat([AlchemyAccounts, Token])

  setup do
    original = System.get_env("SECRET_KEY_BASE")

    on_exit(fn ->
      case original do
        nil -> System.delete_env("SECRET_KEY_BASE")
        value -> System.put_env("SECRET_KEY_BASE", value)
      end
    end)

    :ok
  end

  for size <- [64, 128] do
    test "round trips a token with an exactly #{size}-byte secret" do
      put_secret(unquote(size))
      id = Ecto.UUID.generate()
      expiry = System.system_time(:second) + 3_600

      assert {:ok, token} = issue(id, expiry)
      assert {:ok, ^id} = verify(token, now: fn -> expiry - 1 end)

      [version, encoded_id, encoded_expiry, encoded_mac] = String.split(token, ".")
      assert version == "v1"
      assert encoded_id == Base.url_encode64(id, padding: false)
      assert encoded_expiry == Integer.to_string(expiry)
      assert {:ok, mac} = Base.url_decode64(encoded_mac, padding: false)
      assert byte_size(mac) == 32

      secret = System.fetch_env!("SECRET_KEY_BASE")
      key = :crypto.mac(:hmac, :sha256, secret, "alchemy_accounts.token.v1")
      signed = Enum.join([version, encoded_id, encoded_expiry], ".")
      assert mac == :crypto.mac(:hmac, :sha256, key, signed)
    end
  end

  test "tampering each encoded field fails closed, including after expiry" do
    put_secret(64)
    id = Ecto.UUID.generate()
    expiry = System.system_time(:second) + 3_600
    assert {:ok, token} = issue(id, expiry)
    [version, encoded_id, encoded_expiry, encoded_mac] = String.split(token, ".")

    different_id = Ecto.UUID.generate()
    refute different_id == id
    encoded_different_id = Base.url_encode64(different_id, padding: false)

    assert {:error, :invalid_token} =
             verify(Enum.join([version, encoded_different_id, encoded_expiry, encoded_mac], "."),
               now: fn -> expiry - 1 end
             )

    tampered = [
      Enum.join(["v2", encoded_id, encoded_expiry, encoded_mac], "."),
      Enum.join([version, encoded_id, Integer.to_string(expiry + 1), encoded_mac], "."),
      Enum.join([version, encoded_id, encoded_expiry, flip(encoded_mac)], ".")
    ]

    for altered <- tampered do
      assert {:error, :invalid_token} = verify(altered, now: fn -> expiry + 1 end)
    end

    for malformed <- ["", "v1", token <> ".extra", "v1..0.", "v1.@@.0.@@"] do
      assert {:error, :invalid_token} = verify(malformed)
    end
  end

  test "expiry is valid immediately before and expired at and after the boundary" do
    put_secret(64)
    id = Ecto.UUID.generate()
    expiry = System.system_time(:second) + 3_600
    assert {:ok, token} = issue(id, expiry)
    assert {:ok, ^id} = verify(token, now: fn -> expiry - 1 end)
    assert {:error, :expired} = verify(token, now: fn -> expiry end)
    assert {:error, :expired} = verify(token, now: fn -> expiry + 1 end)
  end

  test "accepts the largest 12-digit expiry" do
    put_secret(64)
    id = Ecto.UUID.generate()
    expiry = 999_999_999_999
    assert {:ok, token} = issue(id, expiry)
    assert {:ok, ^id} = verify(token, now: fn -> expiry - 1 end)
    assert {:error, :expired} = verify(token, now: fn -> expiry end)
  end

  test "calls the supplied clock exactly once per verify" do
    put_secret(64)
    id = Ecto.UUID.generate()
    expiry = System.system_time(:second) + 3_600
    assert {:ok, token} = issue(id, expiry)

    assert {:ok, ^id} =
             verify(token,
               now: fn ->
                 send(self(), :clock_called)
                 expiry - 1
               end
             )

    assert_received :clock_called
    refute_received :clock_called
  end

  test "rejects padded and non-canonical base64url encodings" do
    put_secret(64)
    id = Ecto.UUID.generate()
    expiry = System.system_time(:second) + 3_600
    assert {:ok, token} = issue(id, expiry)
    [version, encoded_id, encoded_expiry, encoded_mac] = String.split(token, ".")

    altered = [
      Enum.join([version, encoded_id <> "=", encoded_expiry, encoded_mac], "."),
      Enum.join([version, encoded_id, encoded_expiry, encoded_mac <> "="], "."),
      Enum.join([version, encoded_id, encoded_expiry, noncanonical_tail(encoded_mac)], ".")
    ]

    for token <- altered do
      assert {:error, :invalid_token} = verify(token, now: fn -> expiry - 1 end)
    end
  end

  test "oversized id and MAC fields are rejected" do
    put_secret(64)
    id = Ecto.UUID.generate()
    expiry = System.system_time(:second) + 3_600
    assert {:ok, token} = issue(id, expiry)
    [version, encoded_id, encoded_expiry, encoded_mac] = String.split(token, ".")
    oversized = String.duplicate("A", 10_000)

    for altered <- [
          Enum.join([version, oversized, encoded_expiry, encoded_mac], "."),
          Enum.join([version, encoded_id, encoded_expiry, oversized], ".")
        ] do
      assert {:error, :invalid_token} = verify(altered, now: fn -> expiry - 1 end)
    end
  end

  test "invalid ids and expiries are rejected and canonical encodings are required" do
    put_secret(64)
    id = Ecto.UUID.generate()

    for bad_id <- ["", String.upcase(id), "not-a-uuid", 1],
        bad_expiry <- [0, 1] do
      assert {:error, :invalid_input} = issue(bad_id, bad_expiry)
    end

    for expiry <- [-1, 1.0, "1", 1_000_000_000_000] do
      assert {:error, :invalid_input} = issue(id, expiry)
    end

    assert {:ok, token} = issue(id, 10)
    [version, encoded_id, _expiry, encoded_mac] = String.split(token, ".")

    for bad_expiry <- ["00", "01", "-1", "1" <> String.duplicate("0", 12)] do
      assert {:error, :invalid_token} =
               verify(Enum.join([version, encoded_id, bad_expiry, encoded_mac], "."))
    end

    for bad_id <- [String.upcase(id), "not-a-uuid"] do
      assert {:error, :invalid_token} =
               verify(signed_token(bad_id, "10"), now: fn -> 0 end)
    end

    for bad_expiry <- ["00", "01", "-1", "1" <> String.duplicate("0", 12)] do
      assert {:error, :invalid_token} =
               verify(signed_token(id, bad_expiry), now: fn -> 0 end)
    end
  end

  test "missing, empty and short secrets return explicit errors on issue and verify" do
    put_secret(64)
    id = Ecto.UUID.generate()
    expiry = System.system_time(:second) + 3_600
    assert {:ok, token} = issue(id, expiry)

    for size <- [nil, 0, 1, 63] do
      if size == nil, do: System.delete_env("SECRET_KEY_BASE"), else: put_secret(size)
      assert {:error, :invalid_secret} = issue(id, expiry)
      assert {:error, :invalid_secret} = verify(token)
    end
  end

  test "accounts token works when only accounts is configured in a peer" do
    put_secret(64)
    refute :alchemy_web in Application.spec(:alchemy_accounts, :applications)
    id = Ecto.UUID.generate()
    expiry = System.system_time(:second) + 3_600

    secret = System.fetch_env!("SECRET_KEY_BASE")
    paths = :code.get_path()

    {:ok, peer, _node} =
      :peer.start_link(%{
        connection: :standard_io,
        args: [~c"-pa" | paths],
        env: [{~c"SECRET_KEY_BASE", String.to_charlist(secret)}]
      })

    try do
      :ok = :peer.call(peer, Application, :load, [:alchemy_core])
      :ok = :peer.call(peer, Application, :load, [:alchemy_accounts])

      env =
        Enum.map(
          [
            :alchemy_core,
            :alchemy_runtime,
            :alchemy_accounts,
            :logger,
            :ecto,
            :ecto_sql,
            :postgrex,
            :db_connection
          ],
          fn app -> {app, Application.get_all_env(app)} end
        )

      :ok = :peer.call(peer, Application, :put_all_env, [env])
      :ok = :peer.call(peer, Logger, :configure, [[level: :warning]])

      :ok =
        :peer.call(peer, Application, :put_env, [:alchemy_runtime, :plugins, [:alchemy_accounts]])

      assert {:ok, _} = :peer.call(peer, Application, :ensure_all_started, [:alchemy_accounts])

      started =
        :peer.call(peer, Application, :started_applications, [])
        |> Enum.map(&elem(&1, 0))

      assert :alchemy_accounts in started
      assert Enum.filter(started, &(&1 in [:alchemy_web, :phoenix, :plug, :bandit])) == []

      assert {:ok, token} = :peer.call(peer, @token, :issue, [id, expiry])
      assert {:ok, ^id} = :peer.call(peer, @token, :verify, [token])
    after
      :peer.stop(peer)
    end
  end

  defp issue(id, expiry), do: apply(@token, :issue, [id, expiry])
  defp verify(token, opts \\ []), do: apply(@token, :verify, [token, opts])

  defp put_secret(size) do
    secret = Base.encode64(:crypto.strong_rand_bytes(max(size, 1))) |> binary_part(0, size)
    assert byte_size(secret) == size
    System.put_env("SECRET_KEY_BASE", secret)
  end

  defp flip(<<first, rest::binary>>) do
    alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"

    replacement =
      Enum.find_value([1, 2, 4, 8, 16, 32, 64], fn bit ->
        candidate = <<Bitwise.bxor(first, bit)>>
        if String.contains?(alphabet, candidate), do: candidate
      end)

    replacement <> rest
  end

  defp signed_token(id, expiry) do
    signed = Enum.join(["v1", Base.url_encode64(id, padding: false), expiry], ".")

    key =
      :crypto.mac(
        :hmac,
        :sha256,
        System.fetch_env!("SECRET_KEY_BASE"),
        "alchemy_accounts.token.v1"
      )

    mac = :crypto.mac(:hmac, :sha256, key, signed)
    signed <> "." <> Base.url_encode64(mac, padding: false)
  end

  defp noncanonical_tail(encoded) do
    alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
    prefix = binary_part(encoded, 0, byte_size(encoded) - 1)
    last = binary_part(encoded, byte_size(encoded) - 1, 1)
    {index, 1} = :binary.match(alphabet, last)
    assert rem(index, 4) == 0
    prefix <> <<:binary.at(alphabet, index + 1)>>
  end
end
