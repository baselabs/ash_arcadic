# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Integration.LikeTest do
  use AshArcadic.Test.IntegrationCase

  require Ash.Expr
  require Ash.Query

  alias Ash.Resource.Info
  alias AshArcadic.Errors.UnsupportedFilter
  alias AshArcadic.Functions.Like

  defmodule Document do
    use Ash.Resource, domain: AshArcadic.Test.Domain, data_layer: AshArcadic.DataLayer

    arcade do
      client(AshArcadic.Test.IntegrationClient)
      label(:LikeDocument)
      sensitive([:secret])
    end

    attributes do
      attribute :id, :string, primary_key?: true, allow_nil?: false, public?: true
      attribute :org_id, :string
      attribute :title, :string, source: :stored_title, public?: true, constraints: [trim?: false]
      attribute :nickname, :ci_string, public?: true
      attribute :secret, :binary, public?: true
      attribute :flagged, :boolean
    end

    multitenancy do
      strategy :attribute
      attribute :org_id
    end

    actions do
      default_accept [:id, :title, :nickname]
      defaults [:create, :update]

      read :read do
        primary? true
        pagination keyset?: true, required?: false
      end

      create :upsert do
        upsert? true
      end
    end
  end

  setup_all %{admin: admin} do
    Arcadic.command!(admin, "CREATE VERTEX TYPE LikeDocument", %{}, language: "sql")
    :ok
  end

  setup %{admin: admin} do
    on_exit(fn -> Arcadic.command!(admin, "MATCH (n:LikeDocument) DETACH DELETE n") end)
    :ok
  end

  defp insert(id, title, opts \\ []) do
    attrs = %{id: id, title: title, nickname: opts[:nickname]}
    Ash.create!(Document, attrs, tenant: opts[:tenant] || "local")
  end

  defp ids(query) do
    query
    |> Ash.Query.sort(:id)
    |> Ash.read!(tenant: "local")
    |> Enum.map(& &1.id)
  end

  test "regex metacharacters and escaped LIKE wildcards match literally across the whole value" do
    title = "literal.*([${^|+?}]\\E%_終"
    pattern = "literal.*([${^|+?}]\\\\E\\%\\_終"
    insert("exact", title)
    insert("prefix", "before " <> title)
    insert("suffix", title <> "\n")
    insert("wildcard", String.replace(title, "%_", "other"))

    assert ids(Ash.Query.filter(Document, like(title, ^pattern))) == ["exact"]
  end

  test "wildcards span newlines and an underscore consumes exactly one Unicode code point" do
    insert("newline", "a\nz")
    insert("emoji", "a🙂z")
    insert("two", "aé🙂z")
    insert("zero", "az")
    insert("null", nil)

    assert ids(Ash.Query.filter(Document, like(title, "a_z"))) == ["emoji", "newline"]

    assert ids(Ash.Query.filter(Document, like(title, "a%z"))) ==
             ["emoji", "newline", "two", "zero"]

    assert ids(Ash.Query.filter(Document, not like(title, "a%z"))) == []
  end

  test "LIKE preserves case and ILIKE folds Unicode on strings and ci_strings" do
    insert("lower", "éclair", nickname: "élan")
    insert("upper", "ÉCLAIR", nickname: "ÉLAN")

    assert ids(Ash.Query.filter(Document, like(title, "écl%"))) == ["lower"]
    assert ids(Ash.Query.filter(Document, ilike(title, "écl%"))) == ["lower", "upper"]
    assert ids(Ash.Query.filter(Document, like(nickname, "él%"))) == ["lower"]

    assert ids(Ash.Query.filter(Document, ilike(nickname, ^Ash.CiString.new("él%")))) ==
             ["lower", "upper"]
  end

  test "tenant scoping is preserved through keyset streaming and per-aggregate filters" do
    insert("foreign", "Écho three", tenant: "foreign")
    insert("first", "Écho one")
    insert("second", "écho two")
    insert("other", "Elsewhere")

    streamed =
      Document
      |> Ash.Query.filter(ilike(title, "écho%"))
      |> Ash.Query.sort(:id)
      |> Ash.stream!(tenant: "local", batch_size: 1)
      |> Enum.map(& &1.id)

    assert streamed == ["first", "second"]

    assert {:ok, %{matching: 2}} =
             Ash.aggregate(
               Document,
               {:matching, :count, query: [filter: Ash.Expr.expr(ilike(title, "écho%"))]},
               tenant: "local"
             )
  end

  test "the public read and the compiler both reject pattern matching on a sensitive field" do
    marker = "private-pattern"
    query = Ash.Query.filter(Document, like(secret, ^marker))
    assert {:error, error} = Ash.read(query, tenant: "local")
    message = Exception.message(error)
    assert message =~ "cannot be applied to `secret`"
    refute message =~ marker

    ref = %Ash.Query.Ref{attribute: Info.attribute(Document, :secret)}
    expr = struct(Like, arguments: [ref, marker])
    query = AshArcadic.DataLayer.resource_to_query(Document, AshArcadic.Test.Domain)

    assert {:error, %UnsupportedFilter{field: :secret} = error} =
             AshArcadic.DataLayer.filter(query, expr, Document)

    refute Exception.message(error) =~ marker
  end

  test "upsert conditions and atomic SET evaluate the pattern against the stored row" do
    insert("one", "Écho")
    condition = Ash.Expr.expr(ilike(title, "é%"))

    updated =
      Document
      |> Ash.Changeset.for_create(:upsert, %{id: "one", title: "Bumped"}, tenant: "local")
      |> Ash.create!(upsert_condition: condition)

    assert updated.title == "Bumped"

    updated =
      updated
      |> Ash.Changeset.for_update(:update, %{}, tenant: "local")
      |> Ash.Changeset.atomic_update(:flagged, Ash.Expr.expr(like(title, "B%")))
      |> Ash.update!()

    assert updated.flagged == true
  end

  test "string-match functions yield booleans and keep null in an atomic SET" do
    insert("hit", "Bumped")
    insert("blank", nil)

    for {expression, expected} <- [
          {Ash.Expr.expr(contains(title, "mpe")), true},
          {Ash.Expr.expr(contains(title, "zzz")), false},
          {Ash.Expr.expr(string_starts_with(title, "Bu")), true},
          {Ash.Expr.expr(string_starts_with(title, "zz")), false},
          {Ash.Expr.expr(string_ends_with(title, "ed")), true},
          {Ash.Expr.expr(string_ends_with(title, "zz")), false}
        ] do
      assert flag("hit", expression) == expected
      assert flag("blank", expression) == nil
    end
  end

  defp flag(id, expression) do
    Document
    |> Ash.get!(id, tenant: "local")
    |> Ash.Changeset.for_update(:update, %{}, tenant: "local")
    |> Ash.Changeset.atomic_update(:flagged, expression)
    |> Ash.update!()
    |> Map.fetch!(:flagged)
  end
end
