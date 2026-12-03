# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Integration.OrderedDecimalTest do
  use AshArcadic.Test.IntegrationCase,
    parameterize:
      [%{transport: Arcadic.Transport.HTTP}] ++
        if(System.get_env("ARCADIC_TEST_GRPC_PORT"),
          do: [%{transport: Arcadic.Transport.Grpc}],
          else: []
        )

  alias AshArcadic.Cast
  alias AshArcadic.Test.IntegrationClient

  require Ash.Query

  defmodule Document do
    @moduledoc false
    use Ash.Resource, domain: AshArcadic.Test.Domain, data_layer: AshArcadic.DataLayer

    arcade do
      client IntegrationClient
      label :OrderedDecimalDoc
    end

    attributes do
      attribute :id, :string, primary_key?: true, allow_nil?: false, public?: true
      attribute :amount, :decimal, source: :stored_amount, public?: true
    end

    actions do
      default_accept [:id, :amount]
      defaults [:read, :create, :update, :destroy]

      update :assign_amount do
        argument :value, :decimal, allow_nil?: false
        change atomic_update(:amount, expr(^arg(:value)))
      end
    end
  end

  setup_all %{admin: admin, transport: transport} do
    assert IntegrationClient.conn().transport == transport

    for sql <- [
          "ALTER DATABASE `arcadedb.indexDefaultPageSize` 8192",
          "CREATE VERTEX TYPE OrderedDecimalDoc",
          "CREATE PROPERTY OrderedDecimalDoc.stored_amount STRING"
        ] do
      Arcadic.command!(admin, sql, %{}, language: "sql")
    end

    :ok
  end

  setup %{admin: admin} do
    on_exit(fn -> Arcadic.command!(admin, "MATCH (n:OrderedDecimalDoc) DETACH DELETE n") end)
    :ok
  end

  test "CRUD, bulk writes, and a typed literal atomic return exact values" do
    original = Decimal.new("9007199254740992.0100")
    canonical = Decimal.new("9007199254740992.01")
    updated = Decimal.new("-0.000000000000001")
    created = Ash.create!(Document, %{id: "single", amount: original})
    assert Ash.get!(Document, "single").amount == canonical
    assert Ash.update!(created, %{amount: updated}).amount == updated

    assert %Ash.BulkResult{status: :success} =
             Ash.bulk_create(
               [%{id: "bulk", amount: original}, %{id: "null", amount: nil}],
               Document,
               :create,
               return_errors?: true
             )

    record = Ash.get!(Document, "bulk")
    assert record.amount == canonical

    record = Ash.update!(record, %{value: Decimal.new("100.00")}, action: :assign_amount)
    assert record.amount == Decimal.new("100")
    assert Ash.get!(Document, "bulk").amount == Decimal.new("100")
    assert Ash.get!(Document, "null").amount == nil

    Ash.destroy!(record)
    assert {:error, _} = Ash.get(Document, "bulk")
  end

  test "indexed and unindexed comparisons agree with numeric order, including adjacent wide values",
       %{admin: admin} do
    low = Decimal.new("9007199254740992.01")
    high = Decimal.new("9007199254740992.02")
    values = [{"a", "-10"}, {"b", "-2.00"}, {"c", "0"}, {"d", "2"}, {"e", "10"}]

    seed =
      Enum.map(values, fn {id, amount} -> %{id: id, amount: Decimal.new(amount)} end) ++
        [%{id: "low", amount: low}, %{id: "high", amount: high}, %{id: "nil", amount: nil}]

    assert %Ash.BulkResult{status: :success} = Ash.bulk_create(seed, Document, :create)

    two = Decimal.new("2.000")
    members = [two, high, nil]

    checks = [
      {Ash.Query.filter(Document, amount == ^two), ["d"]},
      {Ash.Query.filter(Document, amount != ^two), ["a", "b", "c", "e", "low", "high"]},
      {Ash.Query.filter(Document, amount < ^two), ["a", "b", "c"]},
      {Ash.Query.filter(Document, amount <= ^two), ["a", "b", "c", "d"]},
      {Ash.Query.filter(Document, amount > ^low), ["high"]},
      {Ash.Query.filter(Document, amount >= ^low), ["low", "high"]},
      {Ash.Query.filter(Document, amount in ^members), ["d", "high"]},
      {Ash.Query.filter(Document, amount not in ^members), ["a", "b", "c", "e", "low"]},
      {Ash.Query.filter(Document, is_nil(amount)), ["nil"]}
    ]

    range = "MATCH (n:OrderedDecimalDoc) WHERE n.stored_amount > $floor RETURN n"

    params = %{"floor" => Cast.serialize_value(low, :decimal)}
    refute Jason.encode!(Arcadic.explain!(admin, range, params)) =~ "NodeIndexRangeScan"
    assert_filters(checks)

    Arcadic.command!(
      admin,
      "CREATE INDEX ON OrderedDecimalDoc (stored_amount) NOTUNIQUE NULL_STRATEGY SKIP",
      %{},
      language: "sql"
    )

    on_exit(fn ->
      Arcadic.command!(admin, "DROP INDEX `OrderedDecimalDoc[stored_amount]`", %{},
        language: "sql"
      )
    end)

    assert Jason.encode!(Arcadic.explain!(admin, range, params)) =~ "NodeIndexRangeScan"
    assert_filters(checks)

    assert ids(Ash.Query.sort(Document, amount: :asc)) ==
             ~w(a b c d e low high nil)

    assert ids(Ash.Query.sort(Document, amount: :desc_nils_last)) ==
             ~w(high low e d c b a nil)

    wide = Decimal.new(1, 10 ** 8_000 + 1, -4_000)
    Ash.create!(Document, %{id: "wide", amount: wide})
    assert [%{amount: ^wide}] = Ash.read!(Ash.Query.filter(Document, amount == ^wide))

    oversized = Decimal.new(1, 10 ** 8_192 + 1, -4_000)
    assert {:error, _} = Ash.create(Document, %{id: "oversized", amount: oversized})
    assert {:error, _} = Ash.get(Document, "oversized")

    key = Cast.serialize_value(high, :decimal)

    assert [%{"stored" => ^key}] =
             Arcadic.query!(
               admin,
               "MATCH (n:OrderedDecimalDoc {id: $id}) RETURN n.stored_amount AS stored",
               %{"id" => "high"}
             )
  end

  if Code.ensure_loaded?(Arcadic.Transport.Bolt) and System.get_env("ARCADIC_TEST_BOLT_PORT") do
    alias AshArcadic.Test.TestURL

    test "Bolt writes and queries adjacent ordered keys", %{admin: admin, transport: transport} do
      if transport == Arcadic.Transport.HTTP do
        port = String.to_integer(System.fetch_env!("ARCADIC_TEST_BOLT_PORT"))
        host = URI.parse(TestURL.base()).host
        password = System.get_env("ARCADIC_TEST_PASSWORD", "arcadedb_dev_password")
        options = [hostname: host, port: port, username: "root", password: password]
        bolt = Arcadic.Transport.Bolt
        pool = start_supervised!(%{id: bolt, start: {bolt, :start_link, [options]}})
        conn = %{admin | transport: bolt, transport_options: [bolt: pool]}
        first = Cast.serialize_value(Decimal.new("9007199254740992.01"), :decimal)
        second = Cast.serialize_value(Decimal.new("9007199254740992.02"), :decimal)

        for {id, key} <- [{"high", second}, {"low", first}] do
          assert {:ok, _} =
                   Arcadic.command(
                     conn,
                     "CREATE (n:OrderedDecimalDoc {id: $id, stored_amount: $amount})",
                     %{"id" => id, "amount" => key}
                   )
        end

        assert [%{"stored" => ^first}, %{"stored" => ^second}] =
                 Arcadic.query!(
                   conn,
                   "MATCH (n:OrderedDecimalDoc) WHERE n.stored_amount >= $floor " <>
                     "RETURN n.stored_amount AS stored ORDER BY stored",
                   %{"floor" => first}
                 )

        assert %{amount: amount} = Ash.get!(Document, "high")
        assert amount == Decimal.new("9007199254740992.02")
      end
    end
  end

  defp assert_filters(checks) do
    for {query, expected} <- checks do
      assert ids(Ash.Query.sort(query, amount: :asc)) == expected
    end
  end

  defp ids(query), do: query |> Ash.read!() |> Enum.map(& &1.id)
end
