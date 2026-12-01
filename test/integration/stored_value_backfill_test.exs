# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Integration.StoredValueBackfillTest do
  use AshArcadic.Test.IntegrationCase

  alias AshArcadic.StoredValueBackfill
  alias AshArcadic.Test.IntegrationClient
  alias AshArcadic.Test.OrgRef
  alias AshArcadic.Test.StoredType

  defmodule Node do
    @moduledoc false
    use Ash.Resource, domain: AshArcadic.Test.Domain, data_layer: AshArcadic.DataLayer

    arcade do
      label(:BackfillNode)
      client(IntegrationClient)
      sensitive([:ciphertext])
      skip([:virtual])
    end

    multitenancy do
      strategy(:attribute)
      attribute(:org_id)
    end

    attributes do
      attribute :id, :string, primary_key?: true, allow_nil?: false, public?: true
      attribute :org_id, :string, public?: true
      attribute :payload, :term, public?: true
      attribute :blobs, {:array, :binary}, public?: true
      attribute :details, :map, constraints: [fields: [body: [type: :binary]]], public?: true
      attribute :badge, StoredType, public?: true
      attribute :ciphertext, :binary
      attribute :virtual, :term
    end

    actions do
      defaults [:read]
    end
  end

  defmodule ContextNode do
    @moduledoc false
    use Ash.Resource, domain: AshArcadic.Test.Domain, data_layer: AshArcadic.DataLayer

    arcade do
      label(:BackfillContextNode)
      client(IntegrationClient)
    end

    multitenancy do
      strategy(:context)
    end

    attributes do
      attribute :id, :string, primary_key?: true, allow_nil?: false, public?: true
      attribute :payload, :term, public?: true
    end

    actions do
      defaults [:read]
    end
  end

  test "backfills a tenant in pages and can repeat with the same evidence", %{admin: admin} do
    tenant = %OrgRef{id: "selected"}
    other = %{"id" => "same", "org_id" => "foreign", "payload" => "YWJj"}
    insert(admin, "BackfillNode", other)

    evidence = Map.new(["same", "next"], &seed_legacy(admin, &1))

    new = Base.encode64(:erlang.term_to_binary("current"))

    current_rid =
      insert(admin, "BackfillNode", %{
        "id" => "current",
        "org_id" => "selected",
        "payload" => new
      })

    evidence = Map.put(evidence, current_rid, %{payload: {:ok, new, "current"}})
    fields = [:payload, :blobs, :details, :badge, :ciphertext]
    opts = [tenant: tenant, batch_size: 1, source: &lookup(evidence, &1, &2)]
    changes = %{scanned: 3, records: 2, properties: 8}

    before = properties(admin)
    assert {:ok, ^changes} = StoredValueBackfill.run(Node, fields, [dry_run?: true] ++ opts)
    assert properties(admin) == before

    assert {:error, :tenant_required} =
             StoredValueBackfill.run(Node, fields, Keyword.delete(opts, :tenant))

    assert {:error, :invalid_attribute} = StoredValueBackfill.run(Node, [:virtual], opts)
    assert {:error, :invalid_attribute} = StoredValueBackfill.run(Node, [:org_id], opts)
    assert {:ok, ^changes} = StoredValueBackfill.run(Node, fields, opts)

    assert %{payload: "abc", blobs: ["YWJj"], details: %{body: "abc"}, badge: "VIP"} =
             Ash.get!(Node, "same", tenant: tenant)

    assert %{payload: "abc", blobs: ["YWJj"]} = Ash.get!(Node, "next", tenant: tenant)
    assert %{payload: "current"} = Ash.get!(Node, "current", tenant: tenant)

    after_backfill = properties(admin)
    assert Enum.find(after_backfill, &(&1["org"] == "foreign")) == hd(before)
    assert Enum.count(after_backfill, &(&1["ciphertext"] == "AAEC")) == 2
    assert Enum.count(after_backfill, &(&1["virtual"] == "unmanaged")) == 2

    assert {:ok, %{scanned: 3, records: 0, properties: 0}} =
             StoredValueBackfill.run(Node, fields, opts)

    assert properties(admin) == after_backfill
  end

  test "missing evidence refuses the page before mutating any records", %{admin: admin} do
    rid =
      insert(admin, "BackfillNode", %{"id" => "known", "org_id" => "refuse", "payload" => 42})

    insert(admin, "BackfillNode", %{"id" => "unknown", "org_id" => "refuse", "payload" => "YWJj"})
    before = properties(admin)

    assert {:error, :source_required} =
             StoredValueBackfill.run(Node, [:payload],
               tenant: "refuse",
               source: &lookup(%{rid => %{payload: {:legacy, 42}}}, &1, &2)
             )

    assert properties(admin) == before
  end

  test "routes a context resource to the named tenant database", %{admin: admin, database: db} do
    tenant = db <> "_backfill"
    database = AshArcadic.Multitenancy.database_name(ContextNode, tenant)
    :ok = Arcadic.Server.create_database!(admin, database)
    on_exit(fn -> Arcadic.Server.drop_database(admin, database) end)

    conn = Arcadic.with_database(admin, database)
    rid = insert(conn, "BackfillContextNode", %{"id" => "context", "payload" => 42})
    source = &lookup(%{rid => %{payload: {:legacy, 42}}}, &1, &2)

    assert {:ok, %{scanned: 1, records: 1, properties: 1}} =
             StoredValueBackfill.run(ContextNode, [:payload], tenant: tenant, source: source)

    assert %{payload: 42} = Ash.get!(ContextNode, "context", tenant: tenant)
  end

  defp seed_legacy(admin, id) do
    old = %{
      "id" => id,
      "org_id" => "selected",
      "payload" => "YWJj",
      "blobs" => ["YWJj"],
      "details" => ~s({"body":"abc"}),
      "badge" => "VIP",
      "ciphertext" => "AAEC",
      "virtual" => "unmanaged"
    }

    rid = insert(admin, "BackfillNode", old)

    {rid,
     %{
       payload: {:ok, old["payload"], "abc"},
       blobs: {:legacy, old["blobs"]},
       details: {:ok, old["details"], %{body: "abc"}},
       badge: {:ok, old["badge"], "VIP"},
       ciphertext: {:ok, old["ciphertext"], <<0, 1, 2>>}
     }}
  end

  defp lookup(evidence, rid, field), do: evidence |> Map.get(rid, %{}) |> Map.get(field, :unknown)

  defp insert(conn, label, properties) do
    label = AshArcadic.Identifier.validate!(label)

    [%{"rid" => rid}] =
      Arcadic.command!(
        conn,
        "CREATE (n:#{label}) SET n += $properties RETURN elementId(n) AS rid",
        %{"properties" => properties}
      )

    rid
  end

  defp properties(conn) do
    Arcadic.query!(
      conn,
      "MATCH (n:BackfillNode) RETURN n.id AS id, n.org_id AS org, n.payload AS payload, " <>
        "n.blobs AS blobs, n.details AS details, n.badge AS badge, " <>
        "n.ciphertext AS ciphertext, n.virtual AS virtual ORDER BY org, id"
    )
  end
end
