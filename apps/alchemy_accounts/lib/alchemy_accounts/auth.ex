defmodule AlchemyAccounts.Auth do
  @moduledoc """
  Account registration, authentication and name availability.

  Every function takes the client's peer address, which is only forwarded as
  telemetry metadata on `[:alchemy_accounts, :auth, op]` events, and an
  optional `:hasher` (default `AlchemyAccounts.Hasher.Argon2`).

  Unknown or invalid names still cost one hash, so the response time does not
  reveal whether an account exists.
  """

  import Ecto.Query, only: [from: 2]

  alias Alchemy.Repo
  alias AlchemyAccounts.Account

  @type peer :: :inet.ip_address() | nil

  @default_hasher AlchemyAccounts.Hasher.Argon2
  # Checked on the raw input, before downcasing, so non-ASCII letters that
  # downcase into ASCII (such as U+212A KELVIN SIGN) are rejected.
  @name_format ~r/\A[A-Za-z0-9_]{3,20}\z/

  defguardp is_octet(value) when is_integer(value) and value in 0..255
  defguardp is_hextet(value) when is_integer(value) and value in 0..65_535

  @doc "Registers an account under its canonical name."
  @spec register(
          %{
            required(:name) => String.t(),
            required(:password) => binary(),
            optional(:email) => String.t() | nil
          },
          peer(),
          keyword()
        ) ::
          {:ok, Account.t()}
          | {:error,
             :invalid_name | :invalid_password | :invalid_email | :name_taken | :email_taken}
  def register(attrs, peer, opts \\ []) do
    validate_peer!(peer)
    hasher = hasher(opts)
    changeset = Account.registration_changeset(%Account{}, attrs)

    result =
      case invalid_reason(changeset) do
        nil -> insert(changeset, hasher)
        reason -> {:error, reason}
      end

    emit(:register, peer, outcome(result))
    result
  end

  @doc "Checks a name and password. Lookup is by canonical name."
  @spec authenticate(String.t(), binary(), peer(), keyword()) ::
          {:ok, Account.t()} | {:error, :invalid_credentials}
  def authenticate(name, password, peer, opts \\ []) do
    validate_peer!(peer)
    hasher = hasher(opts)

    result =
      with {:ok, canonical} <- canonical_name(name),
           true <- valid_password?(password),
           %Account{} = account <- Repo.get_by(Account, name: canonical) do
        if hasher.verify(password, account.password_hash) do
          {:ok, account}
        else
          {:error, :invalid_credentials}
        end
      else
        _ ->
          hasher.no_user_verify()
          {:error, :invalid_credentials}
      end

    emit(:authenticate, peer, outcome(result))
    result
  end

  @doc "Reports whether a name can be registered."
  @spec availability(String.t(), peer(), keyword()) ::
          :available | :taken | {:error, :invalid_name}
  def availability(name, peer, opts \\ []) do
    validate_peer!(peer)
    hasher = hasher(opts)

    result =
      case canonical_name(name) do
        {:ok, canonical} ->
          if Repo.exists?(from(a in Account, where: a.name == ^canonical)) do
            :taken
          else
            hasher.no_user_verify()
            :available
          end

        :error ->
          {:error, :invalid_name}
      end

    emit(:availability, peer, outcome(result))
    result
  end

  @doc """
  Checks a name against ASCII `[A-Za-z0-9_]{3,20}` (no trimming), then
  downcases it. Any non-ASCII character is rejected.
  """
  @spec canonical_name(String.t()) :: {:ok, String.t()} | :error
  def canonical_name(name) when is_binary(name) do
    if Regex.match?(@name_format, name),
      do: {:ok, String.downcase(name, :ascii)},
      else: :error
  end

  def canonical_name(_name), do: :error

  defp validate_peer!(nil), do: :ok

  defp validate_peer!({a, b, c, d})
       when is_octet(a) and is_octet(b) and is_octet(c) and is_octet(d), do: :ok

  defp validate_peer!({a, b, c, d, e, f, g, h})
       when is_hextet(a) and is_hextet(b) and is_hextet(c) and is_hextet(d) and
              is_hextet(e) and is_hextet(f) and is_hextet(g) and is_hextet(h),
       do: :ok

  defp hasher(opts), do: Keyword.get(opts, :hasher, @default_hasher)

  defp valid_password?(password), do: is_binary(password) and byte_size(password) in 8..128

  defp insert(changeset, hasher) do
    password = Ecto.Changeset.get_change(changeset, :password)

    changeset
    |> Ecto.Changeset.put_change(:password_hash, hasher.hash(password))
    |> Ecto.Changeset.delete_change(:password)
    |> Repo.insert()
    |> case do
      {:ok, account} -> {:ok, account}
      {:error, changeset} -> {:error, constraint_reason(changeset)}
    end
  end

  defp invalid_reason(%Ecto.Changeset{valid?: true}), do: nil

  defp invalid_reason(%Ecto.Changeset{errors: errors}) do
    cond do
      Keyword.has_key?(errors, :name) -> :invalid_name
      Keyword.has_key?(errors, :password) -> :invalid_password
      true -> :invalid_email
    end
  end

  defp constraint_reason(%Ecto.Changeset{errors: errors} = changeset) do
    cond do
      unique_error?(errors, :name) -> :name_taken
      unique_error?(errors, :email) -> :email_taken
      true -> invalid_reason(changeset)
    end
  end

  defp unique_error?(errors, field) do
    Enum.any?(errors, fn {key, {_message, meta}} ->
      key == field and meta[:constraint] == :unique
    end)
  end

  defp outcome({:ok, _}), do: :ok
  defp outcome({:error, reason}), do: reason
  defp outcome(atom) when is_atom(atom), do: atom

  defp emit(op, peer, outcome) do
    :telemetry.execute([:alchemy_accounts, :auth, op], %{}, %{peer: peer, outcome: outcome})
  end
end
