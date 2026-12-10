defmodule AlchemyAccounts.Token do
  @moduledoc """
  Signed, expiring account tokens.

  A token binds a canonical account UUID to an expiry (integer Unix seconds)
  and has the form:

      v1.<base64url(account_id)>.<expiry>.<base64url(hmac)>

  Base64url fields carry no padding and the expiry is a canonical decimal of
  1 to 12 digits. The HMAC-SHA256 covers the exact bytes of the first three
  fields, separators included, under a key derived from the
  `SECRET_KEY_BASE` OS environment variable. The raw secret is never used as
  the token key.

  The secret is read on every call and must be at least 64 bytes; otherwise
  both functions return `{:error, :invalid_secret}`. There is no cached or
  default secret.

  Verification checks structure and canonical encodings first, then the MAC
  in constant time, and only then the expiry. A token is valid while
  `now < expires_at`. The optional `:now` is a zero-arity function returning
  integer Unix seconds; it defaults to `System.system_time(:second)` and is
  called once per `verify/2`.

  Bad input never raises.
  """

  @version "v1"
  @key_label "alchemy_accounts.token.v1"
  @min_secret_bytes 64
  @max_expiry 999_999_999_999
  @mac_bytes 32
  @encoded_id_bytes 48
  @encoded_mac_bytes 43
  # "v1" + "." + id + "." + 1..12 expiry digits + "." + mac
  @min_token_bytes byte_size(@version) + 3 + @encoded_id_bytes + 1 + @encoded_mac_bytes
  @max_token_bytes @min_token_bytes + 11

  @type issue_error :: :invalid_secret | :invalid_input
  @type verify_error :: :invalid_secret | :invalid_token | :expired

  @doc """
  Issues a token for `account_id` that expires at `expires_at`.
  """
  @spec issue(term(), term(), keyword()) :: {:ok, String.t()} | {:error, issue_error()}
  def issue(account_id, expires_at, _opts \\ []) do
    with {:ok, key} <- fetch_key(),
         :ok <- validate_input(account_id, expires_at) do
      signed =
        Enum.join(
          [@version, encode(account_id), Integer.to_string(expires_at)],
          "."
        )

      {:ok, signed <> "." <> encode(sign(key, signed))}
    end
  end

  @doc """
  Verifies `token` and returns the account id it carries.
  """
  @spec verify(term(), keyword()) :: {:ok, String.t()} | {:error, verify_error()}
  def verify(token, opts \\ []) do
    with {:ok, key} <- fetch_key(),
         {:ok, signed, account_id, expires_at, mac} <- parse(token),
         :ok <- check_mac(key, signed, mac) do
      if now(opts) < expires_at, do: {:ok, account_id}, else: {:error, :expired}
    end
  end

  defp fetch_key do
    case System.get_env("SECRET_KEY_BASE") do
      secret when is_binary(secret) and byte_size(secret) >= @min_secret_bytes ->
        {:ok, :crypto.mac(:hmac, :sha256, secret, @key_label)}

      _ ->
        {:error, :invalid_secret}
    end
  end

  defp validate_input(account_id, expires_at) do
    if canonical_uuid?(account_id) and is_integer(expires_at) and expires_at >= 0 and
         expires_at <= @max_expiry do
      :ok
    else
      {:error, :invalid_input}
    end
  end

  # Lengths are checked before any decoding so oversized input is rejected
  # without being processed.
  defp parse(token)
       when is_binary(token) and byte_size(token) >= @min_token_bytes and
              byte_size(token) <= @max_token_bytes do
    with [@version, encoded_id, encoded_expiry, encoded_mac] <-
           :binary.split(token, ".", [:global]),
         true <- byte_size(encoded_id) == @encoded_id_bytes,
         true <- byte_size(encoded_mac) == @encoded_mac_bytes,
         {:ok, account_id} <- decode(encoded_id),
         true <- canonical_uuid?(account_id),
         {:ok, expires_at} <- parse_expiry(encoded_expiry),
         {:ok, mac} <- decode(encoded_mac),
         true <- byte_size(mac) == @mac_bytes do
      signed = Enum.join([@version, encoded_id, encoded_expiry], ".")
      {:ok, signed, account_id, expires_at, mac}
    else
      _ -> {:error, :invalid_token}
    end
  end

  defp parse(_token), do: {:error, :invalid_token}

  defp parse_expiry(encoded) do
    with true <- byte_size(encoded) in 1..12,
         true <- encoded == "0" or not String.starts_with?(encoded, "0"),
         true <- String.match?(encoded, ~r/\A[0-9]+\z/) do
      {:ok, String.to_integer(encoded)}
    else
      _ -> :error
    end
  end

  defp check_mac(key, signed, mac) do
    if :crypto.hash_equals(sign(key, signed), mac), do: :ok, else: {:error, :invalid_token}
  end

  defp canonical_uuid?(value) when is_binary(value) and byte_size(value) == 36 do
    Ecto.UUID.cast(value) == {:ok, value}
  end

  defp canonical_uuid?(_value), do: false

  defp now(opts), do: Keyword.get(opts, :now, fn -> System.system_time(:second) end).()

  defp sign(key, signed), do: :crypto.mac(:hmac, :sha256, key, signed)

  defp encode(bytes), do: Base.url_encode64(bytes, padding: false)

  # Re-encoding rejects padding and non-zero trailing bits, so each token has
  # exactly one accepted spelling.
  defp decode(encoded) do
    case Base.url_decode64(encoded, padding: false) do
      {:ok, bytes} = ok -> if encode(bytes) == encoded, do: ok, else: :error
      :error -> :error
    end
  end
end
