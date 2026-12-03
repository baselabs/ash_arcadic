# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Query.FilterTest do
  use ExUnit.Case, async: true

  require Ash.Query
  alias Ash.Resource.Info
  alias AshArcadic.Errors.UnsupportedFilter
  alias AshArcadic.Query
  alias AshArcadic.Query.Filter

  # Build a real filter via Ash (gates on can?/2 — advertised by this task), then
  # translate its %Ash.Filter{} expression.
  defp t(%Ash.Query{} = q),
    do: Filter.translate(q.filter, %Query{resource: AshArcadic.Test.Basic})

  # Ash >= 3.33 type-checks string-function arguments when it BUILDS a query, so a string function
  # over a non-string field is refused before the data layer sees it. The data layer's own guard
  # must still fail closed if such an expression reaches it, so the guard tests below hand it the
  # expression directly (and assert Ash's refusal separately).
  defp string_fn(mod, field, arg), do: struct(mod, arguments: [basic_ref(field), arg])

  defp basic_ref(field),
    do: %Ash.Query.Ref{
      attribute: Info.attribute(AshArcadic.Test.Basic, field),
      relationship_path: [],
      resource: AshArcadic.Test.Basic
    }

  defp translate_expr(expr), do: Filter.translate(expr, %Query{resource: AshArcadic.Test.Basic})

  test "equality / inequality bind a $param and emit n.attr = / <>" do
    assert {:ok, query, "n.name = $param1"} =
             t(Ash.Query.filter(AshArcadic.Test.Basic, name == "Ann"))

    assert query.params == %{"param1" => "Ann"}

    assert {:ok, _q, "n.name <> $param1"} =
             t(Ash.Query.filter(AshArcadic.Test.Basic, name != "Ann"))
  end

  test "comparison operators emit >, <, >=, <=" do
    assert {:ok, _q, "n.age > $param1"} = t(Ash.Query.filter(AshArcadic.Test.Basic, age > 18))
    assert {:ok, _q, "n.age < $param1"} = t(Ash.Query.filter(AshArcadic.Test.Basic, age < 65))
    assert {:ok, _q, "n.age >= $param1"} = t(Ash.Query.filter(AshArcadic.Test.Basic, age >= 18))
    assert {:ok, _q, "n.age <= $param1"} = t(Ash.Query.filter(AshArcadic.Test.Basic, age <= 65))
  end

  test "in binds a list; is_nil emits IS NULL / NOT (… IS NULL)" do
    assert {:ok, query, "n.name IN $param1"} =
             t(Ash.Query.filter(AshArcadic.Test.Basic, name in ["a", "b"]))

    assert Enum.sort(query.params["param1"]) == ["a", "b"]
    assert {:ok, _q, "n.name IS NULL"} = t(Ash.Query.filter(AshArcadic.Test.Basic, is_nil(name)))

    assert {:ok, _q, "NOT (n.name IS NULL)"} =
             t(Ash.Query.filter(AshArcadic.Test.Basic, not is_nil(name)))
  end

  test "string-match functions emit CONTAINS / STARTS WITH / ENDS WITH with bound params" do
    assert {:ok, query, "n.name CONTAINS $param1"} =
             t(Ash.Query.filter(AshArcadic.Test.Basic, contains(name, "nn")))

    assert query.params == %{"param1" => "nn"}

    assert {:ok, _q, "n.name STARTS WITH $param1"} =
             t(Ash.Query.filter(AshArcadic.Test.Basic, string_starts_with(name, "An")))

    assert {:ok, _q, "n.name ENDS WITH $param1"} =
             t(Ash.Query.filter(AshArcadic.Test.Basic, string_ends_with(name, "nn")))
  end

  test "boolean and/or/not compose parenthesized clauses" do
    assert {:ok, _q, "(n.name = $param1 AND n.age > $param2)"} =
             t(Ash.Query.filter(AshArcadic.Test.Basic, name == "Ann" and age > 1))

    assert {:ok, _q, "(n.name = $param1 OR n.age > $param2)"} =
             t(Ash.Query.filter(AshArcadic.Test.Basic, name == "Ann" or age > 1))

    assert {:ok, _q, "NOT (n.name = $param1)"} =
             t(Ash.Query.filter(AshArcadic.Test.Basic, not (name == "Ann")))
  end

  test "decimal range and membership bind the same canonical key" do
    assert {:ok, query, "n.amount > $param1"} =
             t(Ash.Query.filter(AshArcadic.Test.Basic, amount > ^Decimal.new("1.00")))

    key = AshArcadic.Cast.serialize_value(Decimal.new("1"), :decimal)
    assert query.params == %{"param1" => key}

    values = [Decimal.new("1.0"), nil]

    assert {:ok, query, "NOT (n.amount IN $param1)"} =
             t(Ash.Query.filter(AshArcadic.Test.Basic, amount not in ^values))

    assert query.params == %{"param1" => [key]}

    nil_only = %Ash.Query.Operator.In{left: basic_ref(:amount), right: [nil]}

    assert {:ok, _, "NOT (n.amount <> n.amount)"} =
             translate_expr(%Ash.Query.Not{expression: nil_only})
  end

  test "decimal keys are refused by the direct string predicate path" do
    for operator <- [
          Ash.Query.Function.Contains,
          Ash.Query.Function.StringStartsWith,
          Ash.Query.Function.StringEndsWith,
          AshArcadic.Functions.Like,
          AshArcadic.Functions.ILike
        ] do
      assert {:error, %UnsupportedFilter{field: :amount}} =
               translate_expr(string_fn(operator, :amount, "1"))
    end
  end

  test "a range op on a :binary attr fails LOUD as UnsupportedFilter" do
    assert {:error, %UnsupportedFilter{field: :secret}} =
             t(Ash.Query.filter(AshArcadic.Test.Basic, secret > ^<<1, 2, 3>>))
  end

  test "an attribute-to-attribute comparison is rejected (no bindable value)" do
    assert {:error, %UnsupportedFilter{}} =
             t(Ash.Query.filter(AshArcadic.Test.Basic, name == age))
  end

  # Finding A: an aggregate/calculation Ref in a filter is a COMPUTED value, not a stored ArcadeDB
  # property. Emitting `n.post_count > $p` silently matches NOTHING (a wrong result). The translator
  # must reject it structurally with a value-free %UnsupportedFilter{} naming operator + aggregate.
  test "a comparison on an aggregate Ref fails LOUD as UnsupportedFilter" do
    q = AshArcadic.Test.RelAuthor |> Ash.Query.filter(post_count > 1)

    # PROVE the discriminator is really an aggregate struct (not a stored attribute) — else the
    # assertion below would be vacuous (a stored attr would translate to a WHERE fragment, not error).
    assert %Ash.Query.Operator.GreaterThan{
             left: %Ash.Query.Ref{attribute: %Ash.Query.Aggregate{}}
           } =
             q.filter.expression

    assert {:error,
            %UnsupportedFilter{operator: Ash.Query.Operator.GreaterThan, field: :post_count} = err} =
             Filter.translate(q.filter, %Query{resource: AshArcadic.Test.RelAuthor})

    # value-free (Rule 4): names the aggregate + operator, never a row/threshold value.
    refute Exception.message(err) =~ "1"
  end

  describe "filterable-field guard" do
    test "a value comparison on a SENSITIVE field fails closed value-free (per operator)" do
      # :secret is sensitive (encrypted binary) — plaintext comparison is meaningless.
      assert {:error, %UnsupportedFilter{operator: Ash.Query.Operator.Eq, field: :secret}} =
               t(Ash.Query.filter(AshArcadic.Test.Basic, secret == ^<<1, 2, 3>>))

      assert {:error, %UnsupportedFilter{operator: Ash.Query.Operator.NotEq, field: :secret}} =
               t(Ash.Query.filter(AshArcadic.Test.Basic, secret != ^<<1, 2, 3>>))

      assert {:error, %UnsupportedFilter{field: :secret}} =
               t(Ash.Query.filter(AshArcadic.Test.Basic, secret in [^<<1, 2, 3>>]))

      # range op on the sensitive binary field — rejected (field preserved), value-free.
      {:error, err} = t(Ash.Query.filter(AshArcadic.Test.Basic, secret > ^<<1, 2, 3>>))
      assert %UnsupportedFilter{field: :secret} = err
      refute Exception.message(err) =~ Base.encode64(<<1, 2, 3>>)
    end

    test "a value comparison on a NON-STORED (skip-ped) field fails closed value-free" do
      # :computed is skip-ped → not a stored ArcadeDB property (mirrors the sort guard).
      assert {:error, %UnsupportedFilter{operator: Ash.Query.Operator.Eq, field: :computed}} =
               t(Ash.Query.filter(AshArcadic.Test.Basic, computed == "x"))
    end

    test "a string function on a SENSITIVE field fails closed value-free (per function)" do
      # Ash refuses the query itself (sensitive fields are :binary, not :string) ...
      refute Ash.Query.filter(AshArcadic.Test.Basic, contains(secret, "x")).valid?
      refute Ash.Query.filter(AshArcadic.Test.Basic, string_starts_with(secret, "x")).valid?
      refute Ash.Query.filter(AshArcadic.Test.Basic, string_ends_with(secret, "x")).valid?

      # ... and if the expression reaches the data layer anyway, the string funcs route through
      # string_op → binary_op's reject, carrying the FUNCTION module.
      for mod <- [
            Ash.Query.Function.Contains,
            Ash.Query.Function.StringStartsWith,
            Ash.Query.Function.StringEndsWith
          ] do
        assert {:error, %UnsupportedFilter{operator: ^mod, field: :secret}} =
                 translate_expr(string_fn(mod, :secret, "x"))
      end
    end

    test "is_nil / not is_nil on a sensitive field are ALLOWED (presence, reads no value)" do
      assert {:ok, _q, "n.secret IS NULL"} =
               t(Ash.Query.filter(AshArcadic.Test.Basic, is_nil(secret)))

      assert {:ok, _q, "NOT (n.secret IS NULL)"} =
               t(Ash.Query.filter(AshArcadic.Test.Basic, not is_nil(secret)))
    end

    test "is_nil / not is_nil on a NON-STORED (skip-ped) field fails closed value-free" do
      # :computed is skip-ped → no ArcadeDB property, so `n.computed IS NULL` matches EVERY row
      # (ArcadeDB treats a missing property as null) — the SAME silent-wrong-result footgun the
      # value-comparison guard closes. A presence check is meaningful only on a STORED property;
      # is_nil on a stored SENSITIVE field stays allowed (the presence oracle, spec D9, above).
      assert {:error, %UnsupportedFilter{operator: Ash.Query.Operator.IsNil, field: :computed}} =
               t(Ash.Query.filter(AshArcadic.Test.Basic, is_nil(computed)))

      assert {:error, %UnsupportedFilter{operator: Ash.Query.Operator.IsNil, field: :computed}} =
               t(Ash.Query.filter(AshArcadic.Test.Basic, not is_nil(computed)))
    end

    test "a normal stored non-sensitive field still emits (regression)" do
      assert {:ok, _q, "n.name = $param1"} =
               t(Ash.Query.filter(AshArcadic.Test.Basic, name == "Ann"))

      assert {:ok, _q, "n.age > $param1"} =
               t(Ash.Query.filter(AshArcadic.Test.Basic, age > 18))
    end

    test "nil / non-arcade resource → guard does not reject (cannot check), does not raise" do
      # A resource-less query (the pre-thread changeset_where shape) must not crash.
      f = Ash.Query.filter(AshArcadic.Test.Basic, name == "Ann").filter

      assert {:ok, _q, "n.name = $param1"} =
               Filter.translate(f, %AshArcadic.Query{resource: nil})
    end

    test "a string function with a Ref in a NON-first argument fails closed value-free" do
      # contains(name, <other Ref>) — an attribute-to-attribute in function form. Currently reaches
      # Cast.serialize_value(%Ref{}) and fails LOUD at ArcadeDB; must be a clean UnsupportedFilter.
      # Cover ALL THREE string functions the guard lists (else a dropped module regresses silently).
      # Ash refuses a non-string second argument when it builds the query ...
      refute Ash.Query.filter(AshArcadic.Test.Basic, contains(name, age)).valid?
      refute Ash.Query.filter(AshArcadic.Test.Basic, string_starts_with(name, age)).valid?
      refute Ash.Query.filter(AshArcadic.Test.Basic, string_ends_with(name, age)).valid?

      # ... and the data layer rejects a Ref in the pattern argument whatever its type.
      for mod <- [
            Ash.Query.Function.Contains,
            Ash.Query.Function.StringStartsWith,
            Ash.Query.Function.StringEndsWith
          ],
          other <- [:age, :name] do
        assert {:error, %UnsupportedFilter{operator: ^mod, field: :name}} =
                 translate_expr(string_fn(mod, :name, basic_ref(other)))
      end
    end
  end

  describe "filters on expression calculations and expanded expressions" do
    defp cq, do: %Query{resource: AshArcadic.Test.CalcPerson, params: %{}}
    defp hydrated(%Ash.Query{filter: filter}), do: filter

    test "a raw compound-left comparison (a + b > 5) translates via Expression, params-only" do
      filter = hydrated(Ash.Query.filter(AshArcadic.Test.CalcPerson, a + b > 5))
      {:ok, out, cypher} = Filter.translate(filter, cq())
      assert cypher == "((n.a + n.b) > $param1)"
      assert out.params == %{"param1" => 5}
    end

    test "compound-left with a literal in the left operand threads distinct params (no collision)" do
      filter = hydrated(Ash.Query.filter(AshArcadic.Test.CalcPerson, a + 1 > 5))
      {:ok, out, cypher} = Filter.translate(filter, cq())
      assert cypher == "((n.a + $param1) > $param2)"
      assert out.params == %{"param1" => 1, "param2" => 5}
    end

    test "a raw concat comparison translates" do
      filter =
        hydrated(Ash.Query.filter(AshArcadic.Test.CalcPerson, first <> last == "AdaLovelace"))

      {:ok, _out, cypher} = Filter.translate(filter, cq())
      assert cypher == "((n.first + n.last) = $param1)"
    end

    test "a plain-Ref LEFT with a compound-expression RIGHT (a > b + 1) translates both operands" do
      # Regression: the plain-Ref comparison clauses param-bound the RHS `value` verbatim, so a
      # compound-expression RHS was bound as an UNEVALUATED %Plus{} struct → wrong Cypher /
      # transport crash. Route the RHS expression through Expression too.
      filter = hydrated(Ash.Query.filter(AshArcadic.Test.CalcPerson, a > b + 1))
      {:ok, out, cypher} = Filter.translate(filter, cq())
      assert cypher == "(n.a > (n.b + $param1))"
      assert out.params == %{"param1" => 1}
      refute Enum.any?(out.params, fn {_k, v} -> is_struct(v) end)
    end

    test "a plain-Ref LEFT with a concat RIGHT (first == last <> id) translates both operands" do
      filter = hydrated(Ash.Query.filter(AshArcadic.Test.CalcPerson, first == last <> id))
      {:ok, _out, cypher} = Filter.translate(filter, cq())
      assert cypher == "(n.first = (n.last + n.id))"
    end

    test "filter on an expression calc (full_name) expands + translates (exact, params-only)" do
      filter = hydrated(Ash.Query.filter(AshArcadic.Test.CalcPerson, full_name == "Ada Lovelace"))
      {:ok, out, cypher} = Filter.translate(filter, cq())
      # full_name = first <> " " <> last → the " " and the RHS literal both ride bound params.
      assert cypher == "((n.first + ($param1 + n.last)) = $param2)"
      assert out.params == %{"param1" => " ", "param2" => "Ada Lovelace"}
    end

    test "filter on a calc over a sensitive field fails closed value-free" do
      filter = hydrated(Ash.Query.filter(AshArcadic.Test.CalcPerson, secret_calc == "x"))

      assert {:error, %UnsupportedFilter{}} = Filter.translate(filter, cq())
    end

    test "filter on a MODULE (non-expression) calc fails closed value-free" do
      # greeting is a module calc ({CalcGreeting, []}) — not Cypher-expressible. Must reject, never
      # emit n.greeting (a non-existent property → silent {:ok, []} wrong result — Finding A).
      filter = hydrated(Ash.Query.filter(AshArcadic.Test.CalcPerson, greeting == "Hi Ada"))

      assert {:error, %UnsupportedFilter{operator: _, field: :greeting}} =
               Filter.translate(filter, cq())
    end
  end
end
