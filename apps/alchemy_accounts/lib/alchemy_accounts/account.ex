defmodule AlchemyAccounts.Account do
  @moduledoc """
  A player account: canonical login name, optional email and password hash.

  The plaintext `password` is a redacted virtual field. It only lives in the
  registration changeset, before `AlchemyAccounts.Auth` hashes it.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @type t :: %__MODULE__{
          id: Ecto.UUID.t() | nil,
          name: String.t() | nil,
          email: String.t() | nil,
          password: nil,
          password_hash: String.t() | nil,
          inserted_at: DateTime.t() | nil
        }

  @primary_key {:id, :binary_id, autogenerate: true}

  schema "accounts" do
    field(:name, :string)
    field(:email, :string)
    field(:password, :string, virtual: true, redact: true)
    field(:password_hash, :string, redact: true)

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  @email_format ~r/\A[^@]*@[^@]*\z/

  @doc """
  Casts and validates registration input, including the plaintext password.

  The name is canonicalized by `AlchemyAccounts.Auth.canonical_name/1`. The
  password is counted in bytes.
  The changeset still holds the password; `AlchemyAccounts.Auth` replaces it
  with the hash before inserting.
  """
  @spec registration_changeset(t(), map()) :: Ecto.Changeset.t()
  def registration_changeset(%__MODULE__{} = account, attrs) do
    account
    |> cast(attrs, [:name, :email, :password], empty_values: [])
    |> validate_required([:name, :password])
    |> canonicalize_name()
    |> validate_length(:password, min: 8, max: 128, count: :bytes)
    |> validate_length(:email, min: 3, max: 254, count: :bytes)
    |> validate_format(:email, @email_format)
    |> unique_constraint(:name, name: :accounts_name_index)
    |> unique_constraint(:email, name: :accounts_email_index)
    |> check_constraint(:name, name: :accounts_name_format)
  end

  defp canonicalize_name(changeset) do
    case fetch_change(changeset, :name) do
      {:ok, name} when is_binary(name) ->
        case AlchemyAccounts.Auth.canonical_name(name) do
          {:ok, canonical} -> put_change(changeset, :name, canonical)
          :error -> add_error(changeset, :name, "has invalid format", validation: :format)
        end

      _ ->
        changeset
    end
  end
end
