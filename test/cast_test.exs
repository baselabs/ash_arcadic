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

  test "serialize/load round-trips :decimal as an exact string (no precision loss)" do
    d = Decimal.new("12.340")
    assert Cast.serialize_value(d, {Ash.Type.Decimal, []}) == "12.340"
    assert Cast.load_value("12.340", {Ash.Type.Decimal, []}) == d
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
    assert Cast.load_value("12.34", :decimal) == Decimal.new("12.34")

    for type <- [:time, :decimal, AshArcadic.Test.StoredType] do
      error =
        assert_raise AshArcadic.Errors.BackendFailed, fn ->
          Cast.load_value("invalid private value", type)
        end

      assert error.reason == "stored attribute cast failed"
      refute Exception.message(error) =~ "invalid private value"
    end
  end

  test "range_comparable? is false for binary and decimal storage, true otherwise" do
    refute Cast.range_comparable?(Ash.Type.Binary, [])
    refute Cast.range_comparable?(Ash.Type.Decimal, [])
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
