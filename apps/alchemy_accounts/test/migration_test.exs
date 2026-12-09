defmodule AlchemyAccounts.MigrationTest do
  use ExUnit.Case, async: true

  @insert """
  INSERT INTO accounts (id, name, email, password_hash, inserted_at)
  VALUES ($1::uuid, $2, $3, $4, NOW())
  """

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Alchemy.Repo)
    :ok
  end

  test "email index is partial and unique, and the name index is unique" do
    email_index = indexdef("accounts_email_index")
    assert email_index =~ "UNIQUE"
    assert email_index =~ "(email)"
    assert email_index =~ "WHERE (email IS NOT NULL)"

    name_index = indexdef("accounts_name_index")
    assert name_index =~ "UNIQUE"
    assert name_index =~ "(name)"
  end

  test "the database rejects a second row with the same email" do
    insert_account!("one_name", "dup@example.test")
    assert account_count() == 1

    # query! raises out of the savepoint. query/4 would return {:error, _}
    # and let the transaction commit that savepoint, leaving the sandbox unusable.
    error =
      assert_raise Postgrex.Error, fn ->
        Alchemy.Repo.transaction(fn ->
          insert_account!("two_name", "dup@example.test")
        end)
      end

    assert %Postgrex.Error{postgres: %{constraint: "accounts_email_index"}} = error
    assert account_count() == 1
  end

  defp indexdef(name) do
    %{rows: [[definition]]} =
      Alchemy.Repo.query!(
        "SELECT indexdef FROM pg_indexes WHERE tablename = 'accounts' AND indexname = $1",
        [name]
      )

    definition
  end

  defp insert_account!(name, email) do
    Alchemy.Repo.query!(@insert, [Ecto.UUID.generate(), name, email, "stored-hash"])
  end

  defp account_count do
    %{rows: [[count]]} = Alchemy.Repo.query!("SELECT count(*) FROM accounts", [])
    count
  end
end
