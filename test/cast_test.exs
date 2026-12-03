# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.CastTest do
  use ExUnit.Case, async: true
  alias AshArcadic.Cast

  defmodule BinNewType do
    use Ash.Type.NewType, subtype_of: :binary
  end

  test "serialize_value ISO8601-encodes dates/datetimes; passes native JSON through" do
    assert Cast.serialize_value(~D[2026-07-04], {Ash.Type.Date, []}) == "2026-07-04"

    assert Cast.serialize_value(~U[2026-07-04 12:00:00Z], {Ash.Type.UtcDatetime, []}) ==
             "2026-07-04T12:00:00Z"

    assert Cast.serialize_value("plain", {Ash.Type.String, []}) == "plain"
    assert Cast.serialize_value(42, {Ash.Type.Integer, []}) == 42
  end

  test "binary-storage values round-trip via base64 (no tag), matchable both ways" do
    bytes = <<1, 2, 3, 255>>
    encoded = Cast.serialize_value(bytes, {Ash.Type.Binary, []})
    assert is_binary(encoded) and encoded == Base.encode64(bytes)
    assert Cast.load_value(encoded, {Ash.Type.Binary, []}) == bytes
  end

  test "binary_storage?/2 reflects Ash.Type.storage_type" do
    assert Cast.binary_storage?(Ash.Type.Binary, [])
    refute Cast.binary_storage?(Ash.Type.String, [])
  end

  test "binary_storage?/2 sees through a NewType wrapping :binary (moduledoc round-trip claim)" do
    assert Cast.binary_storage?(BinNewType, [])
  end

  test "nil spec passes binary values through untouched (no spurious base64 decode)" do
    # A valid-base64-shaped string must NOT be guess-decoded when the spec is nil.
    assert Cast.load_value("dGVzdA==", nil) == "dGVzdA=="
    assert Cast.serialize_value("dGVzdA==", nil) == "dGVzdA=="
  end

  test "naive_datetime round-trips via ISO8601" do
    ndt = ~N[2026-07-04 12:00:00]
    encoded = Cast.serialize_value(ndt, {Ash.Type.NaiveDatetime, []})
    assert encoded == NaiveDateTime.to_iso8601(ndt)
    assert Cast.load_value(encoded, {Ash.Type.NaiveDatetime, []}) == ndt
  end

  test "row_to_attrs routes strictly by attribute_map, ignoring @rid/@cat/@type and undeclared keys" do
    row = %{
      "@rid" => "#1:0",
      "@cat" => "v",
      "@type" => "Person",
      "id" => "p1",
      "born" => "2026-07-04",
      "extra" => "x"
    }

    attr_map = %{id: "id", born: "born"}
    types = %{id: {Ash.Type.String, []}, born: {Ash.Type.Date, []}}
    assert Cast.row_to_attrs(row, attr_map, types) == %{id: "p1", born: ~D[2026-07-04]}
  end

  test "serialize/load round-trips :time via ISO8601" do
    assert Cast.serialize_value(~T[12:30:00], {Ash.Type.Time, []}) == "12:30:00"
    assert Cast.load_value("12:30:00", {Ash.Type.Time, []}) == ~T[12:30:00]
  end

  test "decimal keys compare exactly across signs, scales and exponent widths" do
    coefficients = [0, 1, 10, 123, 1230, 12_301, 900_719_925_474_099_201, 10 ** 50 + 1]

    samples =
      for sign <- [1, -1],
          coef <- coefficients,
          exp <- [-100, -99, -10, -9, 0, 1, 9, 10, 99, 100] do
        Decimal.new(sign, coef, exp)
      end

    Decimal.Context.with(%{Decimal.Context.get() | precision: 2}, fn ->
      keys =
        Enum.map(samples, fn value ->
          key = Cast.serialize_value(value, :decimal)
          assert Decimal.eq?(Cast.load_value(key, :decimal), value)
          {value, key}
        end)

      for {left, left_key} <- keys, {right, right_key} <- keys do
        order =
          cond do
            left_key < right_key -> :lt
            left_key > right_key -> :gt
            true -> :eq
          end

        assert order == Decimal.compare(left, right)
      end
    end)
  end

  test "scalar decimal decoding canonicalizes scale, integers and signed zero" do
    for {input, expected} <- [{"12.340", "12.34"}, {"1E+2", "100"}, {"-0.00", "0"}] do
      key = Cast.serialize_value(Decimal.new(input), :decimal)
      assert Cast.load_value(key, :decimal) == Decimal.new(expected)
    end

    assert Cast.serialize_value(nil, :decimal) == nil
    assert Cast.load_value(nil, :decimal) == nil

    for invalid <- ["12.34", "!1/", "!22000/", "!221010/", "!2210110/", 12.34] do
      assert_raise AshArcadic.Errors.BackendFailed, fn -> Cast.load_value(invalid, :decimal) end
    end
  end

  test "scalar decimal dumps refuse nonfinite values without exposing them" do
    for input <- ["NaN", "Infinity", "-Infinity"] do
      value = Decimal.new(input)

      assert_raise AshArcadic.Errors.QueryFailed,
                   ~s(Query failed: "ArcadeDB encode" - "native attribute dump failed"),
                   fn -> Cast.serialize_value(value, :decimal) end
    end
  end

  test "scalar decimal dumps bound the integral expansion to 6,178 digits" do
    limit = Decimal.new(1, 1, 6_178)
    key = Cast.serialize_value(limit, :decimal)
    assert Cast.load_value(key, :decimal) == Decimal.new(1, 10 ** 6_178, 0)

    assert_raise AshArcadic.Errors.QueryFailed,
                 ~s(Query failed: "ArcadeDB encode" - "native attribute dump failed"),
                 fn -> Cast.serialize_value(Decimal.new(1, 1, 6_179), :decimal) end
  end

  test "nested decimal arrays retain the existing representation" do
    spec = {:array, :decimal}
    value = [Decimal.new("12.340"), nil]
    assert Cast.serialize_value(value, spec) == ["12.340", nil]
    assert Cast.load_value(["12.340", nil], spec) == value
  end

  test "load_value applies stored casts using the declared type and constraints" do
    assert Cast.load_value("document", :atom) == :document
    assert Cast.load_value("public", {:atom, [one_of: [:public, :internal]]}) == :public
    assert Cast.load_value("internal", AshArcadic.Test.Visibility) == :internal
    assert Cast.load_value("stored:vip", AshArcadic.Test.StoredType) == "VIP"
  end

  test "native term, UUID and binary-array dumps use the appropriate wire representations" do
    uuid = "2818af0c-16d6-477f-ba13-7da86d183281"
    assert Cast.serialize_value(uuid, :uuid) == uuid

    term = {:wrapped, "hello"}
    wire = Cast.serialize_value(term, :term)
    assert Base.decode64!(wire) == :erlang.term_to_binary(term)
    assert Cast.load_value(wire, :term) == term

    spec = {:array, :binary}
    assert Cast.serialize_value([<<255, 0>>, nil], spec) == ["/wA=", nil]
    assert Cast.load_value(["/wA=", nil], spec) == [<<255, 0>>, nil]
  end

  test "stored cast failures suppress bad values and errors returned by custom types" do
    assert Cast.load_value("12:30:00", :time) == ~T[12:30:00]

    for type <- [:time, :decimal, AshArcadic.Test.StoredType] do
      error =
        assert_raise AshArcadic.Errors.BackendFailed, fn ->
          Cast.load_value("invalid private value", type)
        end

      assert error.reason == "stored attribute cast failed"
      refute Exception.message(error) =~ "invalid private value"
    end
  end

  test "range_comparable? accepts decimal and rejects binary storage" do
    refute Cast.range_comparable?(Ash.Type.Binary, [])
    assert Cast.range_comparable?(Ash.Type.Decimal, [])
    assert Cast.range_comparable?(Ash.Type.Integer, [])
    assert Cast.range_comparable?(Ash.Type.Date, [])
  end

  describe "numeric_storage?/2" do
    test "true only for integer/float storage" do
      assert Cast.numeric_storage?(Ash.Type.Integer, [])
      assert Cast.numeric_storage?(Ash.Type.Float, [])
    end

    test "false for decimal (exact-string), binary, string, boolean, date/time" do
      refute Cast.numeric_storage?(Ash.Type.Decimal, [])
      refute Cast.numeric_storage?(Ash.Type.Binary, [])
      refute Cast.numeric_storage?(Ash.Type.String, [])
      refute Cast.numeric_storage?(Ash.Type.Boolean, [])
      refute Cast.numeric_storage?(Ash.Type.Date, [])
      refute Cast.numeric_storage?(Ash.Type.UtcDatetime, [])
    end
  end
end
