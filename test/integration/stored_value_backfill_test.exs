# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Integration.StoredValueBackfillTest do
  use AshArcadic.Test.IntegrationCase

  alias AshArcadic.Cast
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

      edge :weight do
        label :BackfillWeight
        destination __MODULE__
        properties weight: :decimal
        identity [:weight]
      end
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
      attribute :amount, :decimal, source: :stored_amount, public?: true
      attribute :ciphertext, :binary
      attribute :virtual, :term
    end

    actions do
      defaults([:read])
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
      attribute :amount, :decimal, public?: true
    end

    actions do
      defaults([:read])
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
    foreign = &(&1["org"] == "foreign")
    assert Enum.find(after_backfill, foreign) == Enum.find(before, foreign)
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

    rid =
      insert(conn, "BackfillContextNode", %{"id" => "context", "payload" => 42, "amount" => "1.0"})

    source = &lookup(%{rid => %{payload: {:legacy, 42}, amount: {:legacy, "1.0"}}}, &1, &2)
    fields = [:payload, :amount]

    assert {:ok, %{scanned: 1, records: 1, properties: 2}} =
             StoredValueBackfill.run(ContextNode, fields, tenant: tenant, source: source)

    assert %{payload: 42, amount: amount} = Ash.get!(ContextNode, "context", tenant: tenant)
    assert amount == Decimal.new(1)
  end

  test "decimal uniqueness is preflighted across pages and the whole index", %{admin: admin} do
    for sql <- [
          "CREATE VERTEX TYPE BackfillNode IF NOT EXISTS",
          "CREATE PROPERTY BackfillNode.stored_amount IF NOT EXISTS STRING",
          "CREATE INDEX BackfillAmountUnique ON BackfillNode (stored_amount) UNIQUE NULL_STRATEGY SKIP"
        ] do
      Arcadic.command!(admin, sql, %{}, language: "sql")
    end

    selected = "collision_selected"
    other_tenant = "collision_other"

    on_exit(fn ->
      Arcadic.command!(admin, "DROP INDEX BackfillAmountUnique", %{}, language: "sql")

      Arcadic.command!(
        admin,
        "MATCH (n:BackfillNode) WHERE n.org_id IN $scopes DELETE n",
        %{"scopes" => [selected, other_tenant]}
      )
    end)

    first =
      insert(admin, "BackfillNode", %{
        "id" => "scale_one",
        "org_id" => selected,
        "stored_amount" => "1.0"
      })

    second =
      insert(admin, "BackfillNode", %{
        "id" => "scale_two",
        "org_id" => selected,
        "stored_amount" => "1.00"
      })

    evidence = %{first => %{amount: {:legacy, "1.0"}}, second => %{amount: {:legacy, "1.00"}}}
    source = &lookup(evidence, &1, &2)
    opts = [tenant: selected, batch_size: 1, source: source]

    canonical = Cast.serialize_value(Decimal.new(1), :decimal)

    for {tenant, value, reason} <- [
          {selected, "1.00", :collision},
          {other_tenant, "1.00", :collision},
          {other_tenant, canonical, :collision},
          {other_tenant, "1E0", :invalid_value}
        ] do
      Arcadic.command!(
        admin,
        "MATCH (n:BackfillNode) WHERE elementId(n) = $rid " <>
          "SET n.org_id = $tenant, n.stored_amount = $value",
        %{"rid" => second, "tenant" => tenant, "value" => value}
      )

      query =
        "MATCH (n:BackfillNode) WHERE elementId(n) IN $rids " <>
          "RETURN n.stored_amount AS amount ORDER BY n.id"

      params = %{"rids" => [first, second]}
      expected = [%{"amount" => "1.0"}, %{"amount" => value}]

      for dry_run? <- [true, false] do
        assert {:error, ^reason} =
                 StoredValueBackfill.run(Node, [:amount], [dry_run?: dry_run?] ++ opts)

        assert Arcadic.query!(admin, query, params) == expected
      end
    end
  end

  test "a populated decimal alias can resume after a later page rejects a malformed value", %{
    admin: admin
  } do
    for id <- ["first", "second"] do
      insert(admin, "BackfillNode", %{
        "id" => id,
        "org_id" => "resume",
        "stored_amount" => "0#{id}"
      })
    end

    query =
      "MATCH (n:BackfillNode {org_id: $scope}) " <>
        "RETURN elementId(n) AS rid, n.stored_amount AS amount ORDER BY rid"

    params = %{"scope" => "resume"}
    assert [%{"rid" => first}, %{"rid" => second}] = Arcadic.query!(admin, query, params)

    restore = fn rid, text ->
      Arcadic.command!(
        admin,
        "MATCH (n:BackfillNode) WHERE elementId(n) = $rid SET n.stored_amount = $text",
        %{"rid" => rid, "text" => text}
      )
    end

    restore.(first, "3.00")
    restore.(second, "4E0")
    opts = [tenant: "resume", batch_size: 1]
    old = %{first => "3.00", second => "4E0"}
    source = fn rid, :amount -> {:legacy, Map.fetch!(old, rid)} end

    assert {:error, :invalid_value} =
             StoredValueBackfill.run(Node, [:amount], [source: source, dry_run?: true] ++ opts)

    assert [%{"amount" => "3.00"}, %{"amount" => "4E0"}] = Arcadic.query!(admin, query, params)

    assert {:error, :invalid_value} =
             StoredValueBackfill.run(Node, [:amount], [source: source] ++ opts)

    assert [%{"amount" => key}, %{"amount" => "4E0"}] = Arcadic.query!(admin, query, params)
    assert key == Cast.serialize_value(Decimal.new(3), :decimal)

    restore.(second, "4.00")
    old = %{old | second => "4.00"}
    source = fn rid, :amount -> {:legacy, Map.fetch!(old, rid)} end
    opts = [source: source] ++ opts

    assert {:ok, %{scanned: 2, records: 1, properties: 1}} =
             StoredValueBackfill.run(Node, [:amount], opts)

    assert {:ok, %{scanned: 2, records: 0, properties: 0}} =
             StoredValueBackfill.run(Node, [:amount], opts)

    for {rid, spelling} <- old, do: restore.(rid, spelling)
    assert [%{"amount" => "3.00"}, %{"amount" => "4.00"}] = Arcadic.query!(admin, query, params)
  end

  test "backfills indexed edge decimals without conflating different endpoints", %{admin: admin} do
    for sql <- [
          "CREATE EDGE TYPE BackfillWeight IF NOT EXISTS",
          "CREATE PROPERTY BackfillWeight.weight STRING",
          "CREATE INDEX ON BackfillWeight (`@out`, `@in`, weight) UNIQUE"
        ] do
      Arcadic.command!(admin, sql, %{}, language: "sql")
    end

    ids =
      for tenant <- ["local", "external"], into: %{} do
        for id <- ["source", "dest"] do
          insert(admin, "BackfillNode", %{"id" => id, "org_id" => tenant})
        end

        params = %{"scope" => tenant, "weight" => "12.340"}

        assert [%{"rid" => rid}] =
                 Arcadic.command!(
                   admin,
                   "MATCH (a:BackfillNode {id: 'source', org_id: $scope}), " <>
                     "(b:BackfillNode {id: 'dest', org_id: $scope}) " <>
                     "CREATE (a)-[e:BackfillWeight {org_id: $scope, weight: $weight}]->(b) " <>
                     "RETURN elementId(e) AS rid",
                   params
                 )

        {tenant, rid}
      end

    source = fn rid, :weight ->
      if rid == ids["local"], do: {:legacy, "12.340"}, else: :unknown
    end

    opts = [edge: :weight, tenant: "local", batch_size: 1, source: source]

    assert {:ok, %{scanned: 1, records: 1, properties: 1}} =
             StoredValueBackfill.run(Node, [:weight], opts)

    assert {:ok, %{scanned: 1, records: 0, properties: 0}} =
             StoredValueBackfill.run(Node, [:weight], opts)

    key = Cast.serialize_value(Decimal.new("12.34"), :decimal)

    assert [%{"value" => "12.340"}, %{"value" => ^key}] =
             Arcadic.query!(
               admin,
               "MATCH ()-[e:BackfillWeight]->() RETURN e.weight AS value ORDER BY e.org_id"
             )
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
