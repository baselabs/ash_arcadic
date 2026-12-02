# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Integration.UpsertAttributeTest do
  use AshArcadic.Test.IntegrationCase

  alias Ash.Error.Changes.InvalidChanges
  alias AshArcadic.Schema.{Migration, Plan, Snapshot, Target}
  alias AshArcadic.Test.AttributeDoc

  setup_all %{admin: admin} do
    [target] = Target.derive([AttributeDoc])
    %{up: operations} = Plan.build(%{}, Snapshot.build(target), false)
    assert :ok = Migration.preflight(admin, operations)
    assert :ok = Migration.execute(admin, operations)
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

      assert {:error, %Ash.Error.Invalid{errors: errors} = error} = Ash.create(changeset)
      assert [%InvalidChanges{message: "ArcadeDB error (duplicate_key)", value: nil}] = errors

      for value <- [id, "original-title", "incoming-title", "source-tenant", "incoming-tenant"] do
        refute Exception.message(error) =~ value
        refute inspect(error) =~ value
      end
    end

    assert [%{name: "original-title"}] = Ash.read!(AttributeDoc, tenant: "source-tenant")
    assert [] = Ash.read!(AttributeDoc, tenant: "incoming-tenant")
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
