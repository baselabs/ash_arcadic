# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Test.SchemaHistory do
  @moduledoc false

  alias AshArcadic.Schema.{History, Plan, Snapshot, Target}
  alias AshArcadic.Test.IntegrationClient

  defmodule Client do
    @moduledoc false
    @behaviour AshArcadic.Client

    @impl true
    def conn do
      database = Application.fetch_env!(:ash_arcadic, :schema_history_database)
      Arcadic.Conn.with_database(IntegrationClient.conn(), database)
    end
  end

  defmodule Entry do
    @moduledoc false
    use Ash.Resource, domain: nil, data_layer: AshArcadic.DataLayer

    arcade do
      client Client
      label :SchemaEntry
    end

    attributes do
      attribute :series, :string, primary_key?: true, allow_nil?: false, public?: true

      attribute :sequence, :integer,
        source: :entry_number,
        primary_key?: true,
        allow_nil?: false,
        public?: true

      attribute :org_id, :string, source: :org_key, allow_nil?: false
      attribute :title, :string, allow_nil?: false
    end

    multitenancy do
      strategy :attribute
      attribute :org_id
    end

    actions do
      defaults [:read, create: [:series, :sequence, :title]]

      create :upsert do
        accept [:series, :sequence, :title]
        upsert? true
      end
    end

    identities do
      identity :by_title, [:title]
    end
  end

  defmodule Domain do
    @moduledoc false
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      resource Entry
    end
  end

  defmodule NullableEntry do
    @moduledoc false
    use Ash.Resource, domain: nil, data_layer: AshArcadic.DataLayer

    arcade do
      client Client
      label :SchemaNullableEntry
      skip_unique_indexes [:by_title]
    end

    attributes do
      uuid_primary_key :id
      attribute :org_id, :string, source: :org_key, allow_nil?: false
      attribute :title, :string
      attribute :reference, :string
    end

    multitenancy do
      strategy :attribute
      attribute :org_id
    end

    actions do
      defaults [:read, create: [:title, :reference]]
    end

    identities do
      identity :by_title, [:title]
      identity :by_reference, [:reference], all_tenants?: true
    end
  end

  defmodule NullableDomain do
    @moduledoc false
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      resource NullableEntry
    end
  end

  def write_legacy_history!(target, root) do
    write_history!(target, root, legacy_schema(target))
  end

  def write_legacy_identity_history!(target, root) do
    index = %{
      "name" => "SchemaNullableEntry[title,org_key]",
      "fields" => ["title", "org_key"],
      "kind" => "UNIQUE",
      "nulls" => "SKIP",
      "explicit" => false
    }

    schema =
      update_in(Snapshot.build(target), ["SchemaNullableEntry", "indexes"], fn indexes ->
        Enum.sort_by([index | indexes], & &1["name"])
      end)

    write_history!(target, root, schema)
  end

  defp write_history!(target, root, schema) do
    plan = Plan.build(%{}, schema, false)
    directory = Target.directory(target, root)
    stream = Target.stream_id(target)
    stem = "0000000000000000001_initial"

    snapshot =
      History.canonical(%{
        "format" => 1,
        "stream" => stream,
        "version" => 1,
        "stem" => stem,
        "previous" => nil,
        "schema" => schema
      }) <> "\n"

    source =
      History.header(History.digest(snapshot), nil) <>
        """
        defmodule AshArcadic.Test.LegacyMigration.S#{stream} do
          @behaviour Arcadic.Migration
          alias AshArcadic.Schema.Migration
          def version, do: 1
          def schema_only?, do: true
          def up(conn), do: execute(conn, #{inspect(plan.up, limit: :infinity)})
          def down(conn), do: execute(conn, #{inspect(plan.down, limit: :infinity)})

          defp execute(conn, operations) do
            with :ok <- Migration.preflight(conn, operations) do
              Migration.execute(conn, operations)
            end
          end
        end
        """

    File.mkdir_p!(directory)
    File.write!(Path.join(directory, stem <> ".json"), snapshot)
    File.write!(Path.join(directory, stem <> ".exs"), source)
    schema
  end

  defp legacy_schema(target) do
    update_in(Snapshot.build(target), ["SchemaEntry", "indexes"], fn indexes ->
      Enum.map(indexes, fn
        %{"name" => "SchemaEntry[series,entry_number]"} = index ->
          %{
            index
            | "name" => "SchemaEntry[org_key,series,entry_number]",
              "fields" => ["org_key", "series", "entry_number"]
          }

        index ->
          index
      end)
    end)
  end
end
