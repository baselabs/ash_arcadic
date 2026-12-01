# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Integration.AttributeSourceTest do
  use AshArcadic.Test.IntegrationCase

  require Ash.Expr
  require Ash.Query

  defmodule Document do
    use Ash.Resource,
      domain: AshArcadic.Integration.AttributeSourceTest.Domain,
      data_layer: AshArcadic.DataLayer

    arcade do
      client(AshArcadic.Test.IntegrationClient)
      label(:SourcedDocument)
      vector_index(:embedding, dimensions: 3)

      edge :links do
        label :LINKS
        destination __MODULE__
      end
    end

    multitenancy do
      strategy :attribute
      attribute :tenant_id
    end

    attributes do
      attribute :id, :string, source: :doc_key, primary_key?: true, allow_nil?: false
      attribute :tenant_id, :string, source: :tenant_key
      attribute :title, :string, source: :display_title, public?: true
      attribute :score, :integer, source: :sort_score, public?: true
      attribute :embedding, {:array, :float}, source: :stored_embedding
    end

    identities do
      identity :by_title, [:title]
    end

    actions do
      default_accept [:id, :title, :score, :embedding]
      defaults [:create, :read, :update, :destroy]

      create :upsert_title do
        upsert? true
        upsert_identity :by_title
        upsert_fields [:score]
      end

      read :semantic_search do
        argument :query_vector, {:array, :float}, allow_nil?: false
        argument :k, :integer, allow_nil?: false
        prepare {AshArcadic.Preparations.VectorSearch, index: :embedding}
      end

      update :link do
        require_atomic? false
        argument :destination_id, :string
        change {AshArcadic.Changes.CreateEdge, edge: :links, to: :destination_id}
      end
    end

    relationships do
      has_many :linked, __MODULE__ do
        manual {AshArcadic.ManualRelationships.Traverse, edge_label: :LINKS, max_depth: 1}
      end
    end
  end

  defmodule Domain do
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      resource Document
    end
  end

  setup_all %{admin: admin} do
    Arcadic.command!(admin, "CREATE VERTEX TYPE SourcedDocument", %{}, language: "sql")

    Arcadic.command!(
      admin,
      "CREATE PROPERTY SourcedDocument.stored_embedding ARRAY_OF_FLOATS",
      %{},
      language: "sql"
    )

    :ok
  end

  setup %{admin: admin} do
    on_exit(fn -> Arcadic.command!(admin, "MATCH (n:SourcedDocument) DETACH DELETE n") end)
    :ok
  end

  test "declared sources are the physical properties for writes, filters, and graph paths",
       %{admin: admin} do
    tenant = "east"
    source = Ash.create!(Document, %{id: "a", title: "Alpha"}, tenant: tenant)
    Ash.create!(Document, %{id: "b", title: "Beta"}, tenant: tenant)

    assert [%{"doc_key" => "a", "tenant_key" => "east", "display_title" => "Alpha"}] =
             Arcadic.query!(
               admin,
               "MATCH (n:SourcedDocument) WHERE n.doc_key = $key RETURN n",
               %{"key" => "a"}
             )
             |> Enum.map(&Map.take(&1, ["doc_key", "tenant_key", "display_title"]))

    assert [%{id: "a", title: "Alpha"}] =
             Document |> Ash.Query.filter(title == "Alpha") |> Ash.read!(tenant: tenant)

    source = Ash.update!(source, %{title: "New"}, tenant: tenant)
    assert source.title == "New"

    source = Ash.update!(source, %{destination_id: "b"}, action: :link, tenant: tenant)

    assert %{linked: [%{id: "b", title: "Beta"}]} = Ash.load!(source, :linked, tenant: tenant)

    assert :ok = Ash.destroy(source, tenant: tenant)

    assert [] = Document |> Ash.Query.filter(title == "New") |> Ash.read!(tenant: tenant)

    assert {:ok, %{scanned: 1, records: 0, properties: 0}} =
             AshArcadic.StoredValueBackfill.run(Document, [:title],
               tenant: tenant,
               dry_run?: true,
               source: fn _rid, :title -> {:ok, "Beta", "Beta"} end
             )
  end

  test "record sort and query aggregates use physical properties" do
    tenant = "scoped"
    Ash.create!(Document, %{id: "low", title: "Low", score: 2}, tenant: tenant)
    Ash.create!(Document, %{id: "high", title: "High", score: 8}, tenant: tenant)

    assert [%{id: "high"}, %{id: "low"}] =
             Document |> Ash.Query.sort(score: :desc) |> Ash.read!(tenant: tenant)

    assert {:ok, %{total: 10, lowest: "Low", highest: "High"}} =
             Ash.aggregate(
               Document,
               [
                 {:total, :sum, field: :score},
                 {:lowest, :first, field: :title, query: [sort: [score: :asc]]},
                 {:highest, :first, field: :title, query: [sort: [score: :desc]]}
               ],
               tenant: tenant
             )
  end

  test "upsert by named identity matches the sourced property" do
    tenant = "scoped"
    Ash.create!(Document, %{id: "original", title: "Same", score: 1}, tenant: tenant)

    assert %{id: "original", score: 2} =
             Ash.create!(Document, %{id: "candidate", title: "Same", score: 2},
               action: :upsert_title,
               tenant: tenant
             )

    assert [%{id: "original", title: "Same", score: 2}] = Ash.read!(Document, tenant: tenant)
  end

  test "atomic query writes filter and update by physical properties" do
    tenant = "scoped"
    Ash.create!(Document, %{id: "change", title: "Change", score: 2}, tenant: tenant)
    Ash.create!(Document, %{id: "keep", title: "Keep", score: 9}, tenant: tenant)

    assert %{records: [%{id: "change", score: 5}]} =
             Document
             |> Ash.Query.filter(score == 2)
             |> Ash.bulk_update!(:update, %{score: Ash.Expr.expr(score + 3)},
               tenant: tenant,
               strategy: :atomic,
               return_records?: true
             )

    assert %{records: [%{id: "change"}]} =
             Document
             |> Ash.Query.filter(score == 5)
             |> Ash.bulk_destroy!(:destroy, %{},
               tenant: tenant,
               strategy: :atomic,
               return_records?: true
             )

    assert [%{id: "keep", score: 9}] = Ash.read!(Document, tenant: tenant)
  end

  test "vector search uses the physical index property", %{admin: admin} do
    tenant = "scoped"
    embedding = [1.0, 0.0, 0.0]
    Ash.create!(Document, %{id: "other", embedding: [0.0, 1.0, 0.0]}, tenant: tenant)
    Ash.create!(Document, %{id: "nearest", embedding: embedding}, tenant: tenant)

    Arcadic.Vector.create_dense_index!(admin, "SourcedDocument", "stored_embedding", 3,
      similarity: :cosine
    )

    assert [%{id: "nearest", embedding: ^embedding}] =
             Document
             |> Ash.Query.for_read(:semantic_search, %{query_vector: embedding, k: 1},
               tenant: tenant
             )
             |> Ash.read!()
  end
end
