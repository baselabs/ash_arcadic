# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.StoredValueBackfillTest do
  use ExUnit.Case, async: true

  alias AshArcadic.StoredValueBackfill
  alias AshArcadic.Test.StoredType

  defmodule Term do
    @moduledoc false
    use Ash.Type.NewType, subtype_of: :term
  end

  defmodule Binary do
    @moduledoc false
    use Ash.Type.NewType, subtype_of: :binary
  end

  defmodule Document do
    @moduledoc false
    @derive Jason.Encoder
    defstruct [:body]
  end

  @fields [fields: [body: [type: Ash.Type.Binary]]]
  @union [
    storage: :type_and_value,
    types: [text: [type: Ash.Type.String, constraints: []]]
  ]

  test "terms dump to external terms rather than to their old JSON shape" do
    assert_conversion(:term, 42, {:legacy, 42}, encoded_term(42))
    assert_conversion(:term, "YWJj", {:ok, "YWJj", "abc"}, encoded_term("abc"))
    assert_conversion(Term, "published", {:ok, "published", :published}, encoded_term(:published))

    terms = [42, false]
    assert_conversion({:array, :term}, terms, {:legacy, terms}, Enum.map(terms, &encoded_term/1))
  end

  test "binary arrays preserve literal legacy text, including text that looks encoded" do
    assert_conversion({:array, :binary}, ["YWJj"], {:legacy, ["YWJj"]}, ["WVdKag=="])

    assert_conversion(
      {:array, {:array, :url_encoded_binary}},
      [["abc"], ["YWJj"]],
      {:legacy, [["abc"], ["YWJj"]]},
      [["YWJj"], ["WVdKag=="]]
    )

    assert_conversion({:array, Binary}, ["abc"], {:ok, ["abc"], ["abc"]}, ["YWJj"])
  end

  test "typed maps and structs dump embedded field representations" do
    old = ~s({"body":"abc"})
    new = ~s({"body":"YWJj"})

    assert_conversion({:map, @fields}, old, {:ok, old, %{body: "abc"}}, new)

    assert_conversion(
      {:struct, [{:instance_of, Document} | @fields]},
      old,
      {:ok, old, %Document{body: "abc"}},
      new
    )

    assert_conversion(
      {:array, {:array, :map}},
      [[%{"body" => "abc"}]],
      {:ok, [[%{"body" => "abc"}]], [[%{"body" => "abc"}]]},
      [[old]]
    )
  end

  test "keyword, tuple and union values use their declared field maps" do
    assert_conversion({:keyword, @fields}, [], {:ok, [], []}, "{}")

    # Native tuple writes were rejected in 1.5.0. This row had a field map
    # written outside the typed writer and the tuple is known independently.
    old = %{"body" => "abc"}
    assert_conversion({:tuple, @fields}, old, {:ok, old, {"abc"}}, ~s({"body":"YWJj"}))

    union = %Ash.Union{type: :text, value: "abc"}

    assert_conversion(
      {:union, @union},
      ~s("abc"),
      {:ok, ~s("abc"), union},
      ~s({"type":"text","value":"abc"})
    )
  end

  test "custom native dumps and unchanged scalar binary storage" do
    assert_conversion(StoredType, "VIP", {:ok, "VIP", "VIP"}, "stored:vip")
    assert :unchanged = StoredValueBackfill.convert("YWJj", :binary, {:ok, "YWJj", "abc"})
    assert :unchanged = StoredValueBackfill.convert(nil, :term, :unknown)
  end

  test "boolean atoms move from JSON booleans to native atom strings" do
    assert_conversion(:atom, true, {:ok, true, true}, "true")
  end

  test "decimal evidence must use legacy grammar and preserve numeric value" do
    old = "-012.340"
    new = AshArcadic.Cast.serialize_value(Decimal.new("-12.34"), :decimal)
    assert_conversion(:decimal, old, {:legacy, old}, new)
    assert_conversion(:decimal, old, {:ok, old, Decimal.new("-12.3400")}, new)

    for bad <- ["1E1", "+1", ".1", "1.", " 1", "1\n", "NaN", new, 1] do
      assert {:error, :invalid_value} =
               StoredValueBackfill.convert(bad, :decimal, {:legacy, bad})

      assert {:error, :invalid_value} =
               StoredValueBackfill.convert(bad, :decimal, {:ok, bad, Decimal.new(1)})
    end

    assert {:error, :invalid_value} =
             StoredValueBackfill.convert(old, :decimal, {:ok, old, Decimal.new("-12.35")})
  end

  test "prospective index tuples canonicalize only the selected decimal members" do
    key = AshArcadic.Cast.serialize_value(Decimal.new(1), :decimal)

    members = [true, false, true]

    for spelling <- ["01.00", key] do
      assert {:ok, [^key, "1.00", nil]} =
               StoredValueBackfill.prospective_index_key([spelling, "1.00", nil], members)
    end

    assert {:error, :invalid_value} =
             StoredValueBackfill.prospective_index_key(["1E0", "scope"], [true, false])

    assert {:error, :invalid_response} =
             StoredValueBackfill.prospective_index_key(["1.0"], [true, false])
  end

  test "unknown, stale and unusable evidence fails closed" do
    assert {:error, :source_required} =
             StoredValueBackfill.convert(["YWJj"], {:array, :binary}, :unknown)

    assert {:error, :source_required} =
             StoredValueBackfill.convert("YWJj", :term, {:legacy, "YWJj"})

    assert {:error, :source_mismatch} =
             StoredValueBackfill.convert(["bGl2ZQ=="], {:array, :binary}, {:legacy, ["abc"]})

    assert {:error, :invalid_value} =
             StoredValueBackfill.convert("private", StoredType, {:ok, "private", 42})
  end

  test "option errors return bounded reasons without rendering inputs" do
    assert {:error, :invalid_options} =
             StoredValueBackfill.run(nil, [], batch_size: "private-value")

    assert {:error, :invalid_options} =
             StoredValueBackfill.run(nil, [], batch_szie: 10)

    assert {:error, :source_required} = StoredValueBackfill.run(nil, [], [])
    assert {:error, :source_required} = StoredValueBackfill.run(nil, [], source: "private-value")
  end

  test "context validation accepts string keys and does not enumerate structs" do
    source = fn _rid, _field -> :unknown end

    for context <- [%{"route" => "canary"}, %Document{body: "canary"}] do
      assert {:error, :invalid_resource} =
               StoredValueBackfill.run(nil, [], context: context, source: source)
    end

    assert {:error, :invalid_options} =
             StoredValueBackfill.run(nil, [], context: "canary", source: source)
  end

  defp assert_conversion(spec, old, evidence, new) do
    assert {:ok, ^new} = StoredValueBackfill.convert(old, spec, evidence)
    assert :unchanged = StoredValueBackfill.convert(new, spec, evidence)
  end

  defp encoded_term(value), do: value |> :erlang.term_to_binary() |> Base.encode64()
end
