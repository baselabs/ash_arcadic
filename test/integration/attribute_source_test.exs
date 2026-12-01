defmodule AshArcadic.Integration.AttributeSourceTest do
  use AshArcadic.Test.IntegrationCase

  require Ash.Query

  defmodule Document do
    use Ash.Resource,
      domain: AshArcadic.Integration.AttributeSourceTest.Domain,
      data_layer: AshArcadic.DataLayer

    arcade do
      client(AshArcadic.Test.IntegrationClient)
      label(:SourcedDocument)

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
    end

    actions do
      default_accept [:id, :title]
      defaults [:create, :read, :update, :destroy]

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
end
