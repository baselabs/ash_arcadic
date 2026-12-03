# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Schema.CodegenTest do
  use ExUnit.Case, async: true

  alias AshArcadic.Schema.{Codegen, History, Plan, Snapshot, Target}
  alias AshArcadic.Test.SchemaHistory

  defmodule OfflineClient do
    def conn, do: raise("offline generation called the client")
  end

  defmodule Person do
    use Ash.Resource, domain: nil, data_layer: AshArcadic.DataLayer

    arcade do
      client OfflineClient
      label :SchemaPerson
      skip [:transient]
      skip_unique_indexes [:conditional]

      custom_indexes do
        index [:name, :id], name: :PersonLookup
      end
    end

    attributes do
      uuid_primary_key :id
      attribute :name, :string, source: :display_name
      attribute :transient, :string
    end

    identities do
      identity :by_name, [:name]
      identity :conditional, [:name], where: expr(not is_nil(name))
    end
  end

  defmodule External do
    use Ash.Resource, domain: nil, data_layer: AshArcadic.DataLayer

    arcade do
      client OfflineClient
      label :ExternalPerson
      migrate? false
    end

    attributes do
      uuid_primary_key :id
    end
  end

  defmodule FilteredIdentity do
    use Ash.Resource, domain: nil, data_layer: AshArcadic.DataLayer

    arcade do
      client OfflineClient
    end

    attributes do
      uuid_primary_key :id
      attribute :private_marker, :string
    end

    identities do
      identity :private_identity, [:private_marker], where: expr(not is_nil(private_marker))
    end
  end

  defmodule EqualNulls do
    use Ash.Resource, domain: nil, data_layer: AshArcadic.DataLayer

    arcade do
      client OfflineClient
    end

    attributes do
      uuid_primary_key :id
      attribute :private_marker, :string
    end

    identities do
      identity :private_identity, [:private_marker], nils_distinct?: false
    end
  end

  defmodule ScopedNullableIdentity do
    use Ash.Resource, domain: nil, data_layer: AshArcadic.DataLayer

    arcade do
      client OfflineClient
    end

    attributes do
      uuid_primary_key :id
      attribute :org_id, :string, allow_nil?: false
      attribute :title, :string
    end

    multitenancy do
      strategy :attribute
      attribute :org_id
    end

    identities do
      identity :by_title, [:title]
    end
  end

  defmodule ContextNullableComposite do
    use Ash.Resource, domain: nil, data_layer: AshArcadic.DataLayer

    arcade do
      client OfflineClient
    end

    attributes do
      uuid_primary_key :id
      attribute :category, :string, allow_nil?: false
      attribute :title, :string
    end

    multitenancy do
      strategy :context
    end

    identities do
      identity :by_category_and_title, [:category, :title]
    end
  end

  defmodule ComputedIdentity do
    use Ash.Resource, domain: nil, data_layer: AshArcadic.DataLayer

    arcade do
      client OfflineClient
    end

    attributes do
      uuid_primary_key :id
    end

    calculations do
      calculate :private_marker, :uuid, expr(id)
    end

    identities do
      identity :private_identity, [:private_marker]
    end
  end

  defmodule ContextUnique do
    use Ash.Resource, domain: nil, data_layer: AshArcadic.DataLayer

    arcade do
      client OfflineClient
    end

    multitenancy do
      strategy :context
    end

    attributes do
      uuid_primary_key :id
    end

    identities do
      identity :private_identity, [:id], all_tenants?: true
    end
  end

  defmodule ContextCustomRule do
    use Ash.Resource, domain: nil, data_layer: AshArcadic.DataLayer

    arcade do
      client OfflineClient
      tenant_database {__MODULE__, :tenant_db, []}
    end

    multitenancy do
      strategy :context
    end

    attributes do
      uuid_primary_key :id
      attribute :title, :string
    end

    identities do
      identity :by_title, [:title]
    end

    def tenant_db(_tenant), do: "ContextCustom"
  end

  defmodule SameLabel do
    use Ash.Resource, domain: nil, data_layer: AshArcadic.DataLayer

    arcade do
      client OfflineClient
      label :SchemaPerson
    end

    attributes do
      uuid_primary_key :id
      attribute :name, :integer, source: :display_name
    end
  end

  defmodule KeyedLink do
    use Ash.Resource, domain: nil, data_layer: AshArcadic.DataLayer

    arcade do
      client OfflineClient

      edge :link do
        label :SchemaLink
        destination __MODULE__
        properties role: :integer
        identity [:role]
      end
    end

    attributes do
      uuid_primary_key :id
    end
  end

  defmodule ParallelLink do
    use Ash.Resource, domain: nil, data_layer: AshArcadic.DataLayer

    arcade do
      client OfflineClient

      edge :link do
        label :SchemaLink
        destination __MODULE__
        properties role: :integer
        multiple? true
      end
    end

    attributes do
      uuid_primary_key :id
    end
  end

  defmodule MistypedArgument do
    use Ash.Resource, domain: nil, data_layer: AshArcadic.DataLayer

    arcade do
      client OfflineClient

      edge :link do
        label :SchemaLink
        destination __MODULE__
        properties role: :integer
      end
    end

    attributes do
      uuid_primary_key :id
    end

    actions do
      update :link do
        require_atomic? false
        argument :to, :uuid
        argument :role, :string
        change {AshArcadic.Changes.CreateEdge, edge: :link, to: :to}
      end
    end
  end

  setup do
    dir =
      Path.join(System.tmp_dir!(), "ash_arcadic_codegen_#{System.unique_integer([:positive])}")

    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir, target: hd(Target.derive([Person, External]))}
  end

  test "snapshot uses physical columns, omits excluded declarations and orders output", %{
    target: target
  } do
    assert [%{resources: [Person], unmanaged_resources: [External]}] =
             Target.derive([Person, External])

    assert %{
             "SchemaPerson" => %{
               "properties" => %{"display_name" => %{"type" => "STRING"}},
               "indexes" => indexes
             }
           } = Snapshot.build(target)

    refute Map.has_key?(Snapshot.build(target)["SchemaPerson"]["properties"], "transient")
    assert Enum.any?(indexes, &match?(%{"fields" => ["display_name"], "nulls" => "SKIP"}, &1))
    assert Enum.any?(indexes, &match?(%{"name" => "PersonLookup"}, &1))
    assert Snapshot.build(target) == Snapshot.build(hd(Target.derive([External, Person, Person])))
  end

  test "attribute tenancy scopes declared identities and indexes only stored PK fields for the PK" do
    [target] = Target.derive([SchemaHistory.Entry])
    assert %{"SchemaEntry" => %{"indexes" => indexes}} = Snapshot.build(target)

    assert [
             %{"fields" => ["org_key"], "kind" => "NOTUNIQUE"},
             %{"fields" => ["series", "entry_number"], "kind" => "UNIQUE", "nulls" => "ERROR"},
             %{"fields" => ["title", "org_key"], "kind" => "UNIQUE", "nulls" => "SKIP"}
           ] = indexes
  end

  test "codegen replaces a legacy PK index in both directions", %{dir: dir} do
    [target] = Target.derive([SchemaHistory.Entry])
    before = SchemaHistory.write_legacy_history!(target, dir)
    current = Snapshot.build(target)
    label = "SchemaEntry"

    old_index =
      Enum.find(
        before[label]["indexes"],
        &(&1["name"] == "SchemaEntry[org_key,series,entry_number]")
      )

    new_index =
      Enum.find(current[label]["indexes"], &(&1["name"] == "SchemaEntry[series,entry_number]"))

    assert %{
             up: [{:create_index, ^label, ^new_index}, {:drop_index, ^label, ^old_index, false}],
             down: [{:create_index, ^label, ^old_index}, {:drop_index, ^label, ^new_index, false}],
             data_changes: []
           } = Plan.build(before, current, false)

    assert [%{stem: "0000000000000000002_primary_keys", source: source, snapshot: snapshot}] =
             Codegen.generate([target], dir, name: "primary_keys")

    assert %{"version" => 2, "schema" => ^current} = Jason.decode!(snapshot)
    assert source =~ "def schema_only?, do: true"
    assert source =~ "Migration.preflight(conn, @up)"
    assert source =~ "Migration.preflight(conn, @down)"
    assert Codegen.generate([target], dir, check: true) == []
  end

  test "a context identity on one nullable key still generates a SKIP index" do
    [target] = Target.derive([ContextCustomRule])
    [{_label, %{"indexes" => indexes}}] = Map.to_list(Snapshot.build(target))
    assert Enum.any?(indexes, &match?(%{"fields" => ["title"], "nulls" => "SKIP"}, &1))
  end

  test "codegen drops a skipped legacy identity and preserves a global single-key index", %{
    dir: dir
  } do
    [target] = Target.derive([SchemaHistory.NullableEntry])
    before = SchemaHistory.write_legacy_identity_history!(target, dir)
    current = Snapshot.build(target)
    label = "SchemaNullableEntry"

    assert %{
             up: [{:drop_index, ^label, old_index, false}],
             down: [{:create_index, ^label, old_index}],
             data_changes: []
           } = Plan.build(before, current, false)

    assert %{"fields" => ["title", "org_key"], "kind" => "UNIQUE", "nulls" => "SKIP"} = old_index

    assert [
             %{"fields" => ["id"], "kind" => "UNIQUE"},
             %{"fields" => ["org_key"], "kind" => "NOTUNIQUE"},
             %{"fields" => ["reference"], "kind" => "UNIQUE", "nulls" => "SKIP"}
           ] = current[label]["indexes"]

    assert [%{stem: "0000000000000000002_drop_nullable_unique_indexes", snapshot: snapshot}] =
             Codegen.generate([target], dir, name: "drop_nullable_unique_indexes")

    assert %{"version" => 2, "schema" => ^current} = Jason.decode!(snapshot)
    assert Codegen.generate([target], dir, check: true) == []
  end

  test "check and dry-run leave an absent output directory absent", %{dir: dir, target: target} do
    assert_raise Ash.Error.Framework.PendingCodegen, fn ->
      Codegen.generate([target], dir, check: true)
    end

    assert [%{source: source}] = Codegen.generate([target], dir, dry_run: true)
    assert source =~ "def schema_only?, do: true"
    refute File.exists?(dir)
  end

  test "identical inputs generate identical bytes and detect a tampered or missing sidecar", %{
    dir: dir,
    target: target
  } do
    first = Codegen.generate([target], dir, dry_run: true, name: "initial")
    assert first == Codegen.generate([target], dir, dry_run: true, name: "initial")

    assert [%{stem: stem}] = Codegen.generate([target], dir, name: "initial")
    assert Codegen.generate([target], dir, check: true) == []

    snapshot = Path.join(Target.directory(target, dir), stem <> ".json")
    original = File.read!(snapshot)
    File.write!(snapshot, String.replace(original, "STRING", "LONG"))

    assert_raise Mix.Error, "Generated migration history is inconsistent.", fn ->
      Codegen.generate([target], dir, check: true)
    end

    File.write!(snapshot, original)
    File.rm!(snapshot)

    assert_raise Mix.Error, "Generated migration history is inconsistent.", fn ->
      Codegen.generate([target], dir, check: true)
    end
  end

  test "unsupported identities report the declaration name without values" do
    cases = [
      {FilteredIdentity, :private_identity, "has a filter"},
      {EqualNulls, :private_identity, "requires equal nulls on a nullable key"},
      {ComputedIdentity, :private_identity, "includes a calculated or non-stored key"},
      {ContextUnique, :private_identity, "requires uniqueness across context databases"},
      {ScopedNullableIdentity, :by_title,
       "has a nullable key in a composite index with nils_distinct?: true"},
      {ContextNullableComposite, :by_category_and_title,
       "has a nullable key in a composite index with nils_distinct?: true"}
    ]

    for {resource, identity, reason} <- cases do
      assert_raise Mix.Error,
                   "Identity #{inspect(identity)} #{reason}. Use skip_unique_indexes to manage it separately.",
                   fn -> Snapshot.build(hd(Target.derive([resource]))) end
    end
  end

  test "shared label and edge writer agreement are checked offline" do
    for resources <- [[Person, SameLabel], [KeyedLink, ParallelLink]] do
      assert_raise Mix.Error,
                   "Resources disagree on the physical schema for a shared label.",
                   fn ->
                     Snapshot.build(hd(Target.derive(resources)))
                   end
    end

    assert_raise Mix.Error,
                 "An edge property disagrees with its action argument storage type.",
                 fn ->
                   Snapshot.build(hd(Target.derive([MistypedArgument])))
                 end

    assert_raise Target.Invalid,
                 "Context resources on a schema client must share one tenant database rule.",
                 fn ->
                   Target.derive([ContextUnique, ContextCustomRule])
                 end
  end

  test "source and storage changes are refused until explicitly marked authored" do
    old = %{
      "type" => "STRING",
      "storage" => "string",
      "required" => false,
      "attributes" => ["name"]
    }

    new = %{old | "type" => "LONG", "storage" => "integer"}
    before = property_schema("original_name", old)

    for next <- [property_schema("renamed_property", old), property_schema("original_name", new)] do
      assert_raise Mix.Error,
                   "A property source, storage type or encoding changed. Pass --allow-data-change to author data steps.",
                   fn -> Plan.build(before, next, false) end

      assert %{data_changes: [{"Example", "original_name"}]} = Plan.build(before, next, true)
    end
  end

  test "ordered decimal format is an explicit data change with no DDL" do
    old = %{
      "type" => "STRING",
      "storage" => "decimal",
      "required" => false,
      "attributes" => ["amount"]
    }

    for kind <- ["EDGE", "VERTEX"] do
      before = property_schema("stored_amount", old) |> put_in(["Example", "kind"], kind)

      next =
        put_in(
          before,
          ["Example", "properties", "stored_amount", "encoding"],
          "ordered_decimal_v1"
        )

      assert_raise Mix.Error, ~r/--allow-data-change/, fn -> Plan.build(before, next, false) end

      assert %{up: [], down: [], data_changes: [], decimal_fields: [{"Example", "stored_amount"}]} =
               Plan.build(before, next, true)
    end
  end

  test "codegen records ordered decimal verification for vertices and edges", %{dir: dir} do
    [target] = Target.derive([AshArcadic.Test.DecimalIdentity])
    assert [%{stem: stem, snapshot: snapshot}] = Codegen.generate([target], dir, name: "initial")
    envelope = Jason.decode!(snapshot)
    vertex = ["schema", "DecimalIdentity", "properties", "id"]
    edge = ["schema", "DecimalIdentityLink", "properties", "weight"]

    for path <- [vertex, edge] do
      assert %{"encoding" => "ordered_decimal_v1", "storage" => "decimal", "type" => "STRING"} =
               get_in(envelope, path)
    end

    legacy =
      envelope
      |> update_in(vertex, &Map.delete(&1, "encoding"))
      |> update_in(edge, &Map.delete(&1, "encoding"))
      |> History.canonical()
      |> Kernel.<>("\n")

    directory = Target.directory(target, dir)
    File.write!(Path.join(directory, stem <> ".json"), legacy)
    File.write!(Path.join(directory, stem <> ".exs"), History.header(History.digest(legacy), nil))

    assert [%{source: source}] =
             Codegen.generate([target], dir, name: "order_decimals", allow_data_change: true)

    assert source =~ "@up []"
    assert source =~ "@down []"
    assert source =~ "Migration.ordered_decimals(&1, @decimal_fields)"
    assert source =~ "def schema_only?, do: false"
    assert source =~ "authored_step(conn, :preflight_down)"
    refute source =~ "Migration.empty_properties"
  end

  test "successive migrations link snapshots and authored changes disable auto-resume", %{
    dir: dir,
    target: target
  } do
    assert [%{snapshot: first}] = Codegen.generate([target], dir, name: "initial")
    changed = Target.derive([SameLabel])

    assert [%{source: source, snapshot: second}] =
             Codegen.generate(changed, dir, name: "change_type", allow_data_change: true)

    predecessor = :sha256 |> :crypto.hash(first) |> Base.encode16(case: :lower)
    assert %{"previous" => ^predecessor} = Jason.decode!(second)
    assert source =~ "# ash_arcadic previous sha256: #{predecessor}"
    assert source =~ "def schema_only?, do: false"
    assert source =~ "Migration.empty_properties(&1, @data_fields)"
    assert source =~ ":authored_data_step_required"
    assert Codegen.generate(changed, dir, check: true) == []
  end

  test "named generation squashes the development suffix", %{dir: dir, target: target} do
    assert [%{stem: dev}] = Codegen.generate([target], dir, dev: true)
    assert String.ends_with?(dev, "_dev")

    assert [%{stem: named}] = Codegen.generate([target], dir, name: "initial")
    assert String.ends_with?(named, "_initial")
    assert named != dev

    assert Enum.sort(File.ls!(Target.directory(target, dir))) ==
             [named <> ".exs", named <> ".json"]

    assert Codegen.generate([target], dir, check: true) == []
  end

  defp property_schema(name, property) do
    %{"Example" => %{"kind" => "VERTEX", "indexes" => [], "properties" => %{name => property}}}
  end
end
