# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.DataLayer.EdgeDslTest do
  use ExUnit.Case, async: true
  import Spark.Test, only: [assert_dsl_error: 2]

  alias AshArcadic.DataLayer.Info
  alias AshArcadic.Test.EdgeAttrPerson

  test "Info.edges/1 returns the declared %AshArcadic.Edge{}" do
    assert [%AshArcadic.Edge{} = edge] = Info.edges(EdgeAttrPerson)
    assert edge.__identifier__ == :friends
    assert edge.name == :friends
    assert edge.label == :KNOWS
    assert edge.direction == :outgoing
    assert edge.destination == EdgeAttrPerson
    assert edge.properties == [:since]
    assert edge.multiple? == false
  end

  test "two edge declarations with the same name are rejected" do
    assert_dsl_error %Spark.Error.DslError{path: [:arcade, :friends]} do
      defmodule DuplicateEdges do
        use Ash.Resource,
          domain: AshArcadic.Test.Domain,
          validate_domain_inclusion?: false,
          data_layer: AshArcadic.DataLayer

        arcade do
          client(AshArcadic.Test.MockClient)
          edge :friends, label: :KNOWS, destination: EdgeAttrPerson
          edge :friends, label: :FOLLOWS, destination: EdgeAttrPerson
        end

        attributes do
          uuid_primary_key :id
        end
      end
    end
  end

  test "Info.edges/1 is [] for a resource with no edges" do
    assert Info.edges(AshArcadic.Test.Basic) == []
  end
end
