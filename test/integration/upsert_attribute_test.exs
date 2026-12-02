# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Integration.UpsertAttributeTest do
  use AshArcadic.Test.IntegrationCase,
    parameterize:
      if(System.get_env("ARCADIC_TEST_GRPC_PORT"),
        do: [%{transport: Arcadic.Transport.HTTP}, %{transport: Arcadic.Transport.Grpc}],
        else: [%{transport: Arcadic.Transport.HTTP}]
      )

  alias Ash.Error.Changes.InvalidChanges
  alias AshArcadic.DataLayer
  alias AshArcadic.Schema.{Migration, Plan, Snapshot, Target}
  alias AshArcadic.Test.{AttributeDoc, IntegrationClient, SchemaHistory}
  alias AshArcadic.Transaction

  setup_all %{admin: admin, transport: transport} do
    assert IntegrationClient.conn().transport == transport
    Application.put_env(:ash_arcadic, :schema_history_database, admin.database)
    on_exit(fn -> Application.delete_env(:ash_arcadic, :schema_history_database) end)

    for target <- Target.derive([AttributeDoc, SchemaHistory.Entry]) do
      %{up: operations} = Plan.build(%{}, Snapshot.build(target), false)
      assert :ok = Migration.preflight(admin, operations)
      assert :ok = Migration.execute(admin, operations)
    end

    :ok
  end

  setup %{admin: admin} do
    on_exit(fn -> Arcadic.command!(admin, "MATCH (n:AttributeDoc) DETACH DELETE n") end)
    :ok
  end

  defp upsert(attrs, tenant) do
    AttributeDoc
    |> Ash.Changeset.for_create(:upsert, attrs, tenant: tenant)
    |> Ash.create()
  end

  test "a same-PK create or upsert in another tenant fails with a value-free uniqueness error" do
    id = "private-primary-key"
    Ash.create!(AttributeDoc, %{id: id, name: "original-title"}, tenant: "source-tenant")

    for action <- [:create, :upsert] do
      changeset =
        Ash.Changeset.for_create(
          AttributeDoc,
          action,
          %{id: id, name: "incoming-title"},
          tenant: "incoming-tenant"
        )

      error = assert_unique_error(Ash.create(changeset))

      for value <- [id, "original-title", "incoming-title", "source-tenant", "incoming-tenant"] do
        refute Exception.message(error) =~ value
        refute inspect(error) =~ value
      end
    end

    assert [%{name: "original-title"}] = Ash.read!(AttributeDoc, tenant: "source-tenant")
    assert [] = Ash.read!(AttributeDoc, tenant: "incoming-tenant")
  end

  test "create and upsert reject a reused identity with a fresh primary key" do
    attrs = %{series: "identity-series", sequence: 1, title: "identity-title"}
    opts = [domain: SchemaHistory.Domain, tenant: "identity-tenant"]

    seed = Ash.Changeset.for_create(SchemaHistory.Entry, :create, attrs, opts)
    assert {:ok, _} = Ash.create(seed)

    for action <- [:create, :upsert] do
      changeset =
        Ash.Changeset.for_create(SchemaHistory.Entry, action, %{attrs | sequence: 2}, opts)

      assert_unique_error(Ash.create(changeset))
    end

    query = Ash.Query.for_read(SchemaHistory.Entry, :read, %{}, opts)
    assert [%{sequence: 1}] = Ash.read!(query)
  end

  test "a key taken after an insert is staged returns a uniqueness error at commit", %{
    admin: admin,
    transport: transport
  } do
    id = "commit-duplicate-key"

    result =
      DataLayer.transaction(AttributeDoc, fn ->
        assert %{id: ^id} =
                 Ash.create!(AttributeDoc, %{id: id, name: "staged"}, tenant: "staging-tenant")

        assert %{transport: ^transport, session_id: session} = Transaction.session()
        assert is_binary(session)

        Arcadic.command!(
          admin,
          "INSERT INTO AttributeDoc SET id = :id, org_id = :tenant, name = :name",
          %{"id" => id, "tenant" => "winning-tenant", "name" => "winner"},
          language: "sql"
        )

        :staged
      end)

    assert {:error, %InvalidChanges{message: "ArcadeDB error (duplicate_key)", value: nil}} =
             result

    assert [%{id: ^id, name: "winner"}] = Ash.read!(AttributeDoc, tenant: "winning-tenant")
    assert [] = Ash.read!(AttributeDoc, tenant: "staging-tenant")
  end

  defp assert_unique_error(result) do
    assert {:error, %Ash.Error.Invalid{errors: errors} = error} = result
    assert [%InvalidChanges{message: "ArcadeDB error (duplicate_key)", value: nil}] = errors
    error
  end

  # Positive control: a same-tenant upsert replay MUST still be idempotent (ON
  # MATCH updates the one in-tenant row), proving the tenant-scoped identity does
  # not over-partition and break in-tenant upsert semantics.
  test "same-tenant upsert replay is idempotent (ON MATCH updates the single in-tenant row)" do
    {:ok, _} = upsert(%{id: "y", name: "First"}, "org1")
    {:ok, _} = upsert(%{id: "y", name: "Second"}, "org1")

    {:ok, rows} = AttributeDoc |> Ash.Query.for_read(:read) |> Ash.read(tenant: "org1")
    assert Enum.map(rows, & &1.name) == ["Second"]
    assert length(rows) == 1
  end

  test "bulk upserts insert fresh primary keys and match existing keys in the tenant" do
    attrs = [%{id: "bulk-one", name: "first"}, %{id: "bulk-two", amount: 2}]
    opts = [tenant: "org1", upsert?: true, upsert_fields: [:name, :amount], return_records?: true]

    assert %Ash.BulkResult{status: :success} =
             Ash.bulk_create(attrs, AttributeDoc, :upsert, opts)

    assert %Ash.BulkResult{status: :success} =
             Ash.bulk_create([%{id: "bulk-one", name: "updated"}], AttributeDoc, :upsert, opts)

    rows = Ash.read!(AttributeDoc, tenant: "org1")

    assert Enum.sort(Enum.map(rows, &{&1.id, &1.name, &1.amount})) ==
             [{"bulk-one", "updated", nil}, {"bulk-two", nil, 2}]
  end

  test "bulk creates write primary keys before the first save" do
    attrs = [%{id: "bulk-first", name: "first"}, %{id: "bulk-second", amount: 2}]

    assert %Ash.BulkResult{status: :success, records: records} =
             Ash.bulk_create(attrs, AttributeDoc, :create, tenant: "org1", return_records?: true)

    assert Enum.sort(Enum.map(records, & &1.id)) == ["bulk-first", "bulk-second"]
  end
end
