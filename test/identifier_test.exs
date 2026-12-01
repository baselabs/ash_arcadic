# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.IdentifierTest do
  use ExUnit.Case, async: true
  alias AshArcadic.Identifier

  test "returns the identifier string for a valid atom or binary" do
    assert Identifier.validate!(:Person) == "Person"
    assert Identifier.validate!("Node") == "Node"
  end

  test "raises value-free on an invalid identifier (never echoes the string)" do
    err = assert_raise ArgumentError, fn -> Identifier.validate!("1bad; DROP") end
    refute err.message =~ "1bad"
    refute err.message =~ "DROP"
  end

  test "raises value-free on a leading-underscore identifier (arcadic requires letter-first)" do
    assert_raise ArgumentError, fn -> Identifier.validate!("_x") end
  end

  @tag invalid_identifiers: [nil, true, false]
  test "rejects nil and booleans as identifiers", context do
    for identifier <- context.invalid_identifiers do
      assert_raise ArgumentError, fn -> Identifier.validate!(identifier) end
    end
  end

  test "raises value-free on an invalid atom (the invalid-atom path)" do
    err = assert_raise ArgumentError, fn -> Identifier.validate!(:"1bad") end
    refute err.message =~ "1bad"
  end

  @tag invalid_identifier: 123
  test "raises a value-free ArgumentError on non-atom/binary input", context do
    err = assert_raise ArgumentError, fn -> Identifier.validate!(context.invalid_identifier) end
    refute err.message =~ "123"
  end
end
