# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Schema.MigrationTest do
  use ExUnit.Case, async: true

  alias Arcadic.{Error, TransportError}
  alias AshArcadic.Schema.Migration
  alias AshArcadic.Test.FlakyCommandTransport

  setup do
    conn =
      Arcadic.connect("http://127.0.0.1:9", "ash_arcadic_test",
        auth: {"root", "pw"},
        transport: FlakyCommandTransport
      )

    %{conn: conn}
  end

  test "DDL stops at a lost reply and reports an unknown outcome", %{conn: conn} do
    FlakyCommandTransport.reset([{:error, %TransportError{reason: :outcome_unknown}}])
    operations = [{:create_type, "FirstType", "VERTEX"}, {:create_type, "LaterType", "VERTEX"}]

    assert {:error, :schema_outcome_unknown} = Migration.execute(conn, operations)
    assert FlakyCommandTransport.calls() == 1
  end

  test "a failed prerequisite with a transport error leaves the schema outcome unknown", %{
    conn: conn
  } do
    prerequisite = fn _conn -> {:error, %TransportError{reason: :closed}} end
    FlakyCommandTransport.reset()

    assert {:error, :schema_outcome_unknown} =
             Migration.execute(conn, [{:create_type, "LaterType", "VERTEX"}], [prerequisite])

    assert FlakyCommandTransport.calls() == 0
  end

  test "a taken index name remains a schema command failure", %{conn: conn} do
    FlakyCommandTransport.reset([{:error, %Error{reason: :already_exists}}])

    index = %{
      "name" => "TitleIndex",
      "explicit" => true,
      "fields" => ["title"],
      "kind" => "UNIQUE",
      "nulls" => nil
    }

    assert {:error, :schema_command_failed} =
             Migration.execute(conn, [{:create_index, "Book", index}])

    assert FlakyCommandTransport.calls() == 1
  end
end
