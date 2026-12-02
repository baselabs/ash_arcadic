# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Query.LikeTest do
  use ExUnit.Case, async: true

  require Ash.Query

  alias Ash.Resource.Info
  alias AshArcadic.Errors.UnsupportedFilter
  alias AshArcadic.Functions.{ILike, Like}
  alias AshArcadic.Query
  alias AshArcadic.Query.{Expression, Filter}
  alias AshArcadic.Test.Basic

  defp query, do: %Query{resource: Basic, params: %{"param1" => "existing"}}

  defp ref(name) do
    %Ash.Query.Ref{attribute: Info.attribute(Basic, name), resource: Basic}
  end

  test "Ash resolves both predicates and the compiler binds anchored regexes" do
    pattern = "É.\\%\\_\\\\E%%_"
    like = Ash.Query.filter(Basic, like(name, ^pattern))
    ilike = Ash.Query.filter(Basic, ilike(name, ^Ash.CiString.new(pattern)))

    for {ash_query, flags} <- [{like, "(?s)"}, {ilike, "(?siu)"}] do
      assert ash_query.valid?

      assert {:ok, translated, "(n.name =~ $param2)"} =
               Filter.translate(ash_query.filter, query())

      assert translated.params == %{
               "param1" => "existing",
               "param2" => flags <> "\\AÉ\\.%_\\\\E.*.\\z"
             }
    end
  end

  test "the same predicates compile as values inside a comparison or atomic expression" do
    ash_query = Ash.Query.filter(Basic, ilike(name, "é%") == true)
    assert ash_query.valid?

    case_sql =
      "(CASE WHEN n.name IS NULL THEN null WHEN (n.name =~ $param2) THEN true ELSE false END)"

    assert {:ok, translated, sql} = Filter.translate(ash_query.filter, query())
    assert sql == "(#{case_sql} = $param3)"

    assert translated.params == %{
             "param1" => "existing",
             "param2" => "(?siu)\\Aé.*\\z",
             "param3" => true
           }

    expr = struct(Like, arguments: [ref(:name), ""])
    assert {:ok, translated, ^case_sql} = Expression.translate(expr, query())

    assert translated.params["param2"] == "(?s)\\A\\z"
    assert {:ok, _, "(n.name =~ $param2)"} = Expression.translate_predicate(expr, query())
  end

  test "invalid operands fail closed without carrying their values" do
    marker = "private-pattern"
    related = %{ref(:name) | relationship_path: [:author]}

    for mod <- [Like, ILike],
        translator <- [Filter, Expression],
        {subject, pattern, field} <- [
          {ref(:secret), marker, :secret},
          {ref(:computed), marker, :computed},
          {ref(:age), marker, :age},
          {related, marker, :name},
          {ref(:name), ref(:name), :name},
          {ref(:name), marker <> "\\", :name},
          {ref(:name), <<255>>, :name}
        ] do
      expr = struct(mod, arguments: [subject, pattern])

      assert {:error, %UnsupportedFilter{operator: ^mod, field: ^field} = error} =
               translator.translate(expr, query())

      refute inspect(error) =~ marker
    end
  end
end
