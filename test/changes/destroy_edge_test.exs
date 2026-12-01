# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Changes.DestroyEdgeTest do
  use ExUnit.Case, async: true
  alias AshArcadic.Changes.DestroyEdge
  alias AshArcadic.Test.EdgeAttrPerson

  defp edge(overrides \\ []) do
    struct(
      %AshArcadic.Edge{
        name: :friends,
        label: :KNOWS,
        direction: :outgoing,
        destination: EdgeAttrPerson
      },
      overrides
    )
  end

  test "build_destroy/7 matches the directed edge, scopes both endpoints, DELETEs r" do
    {cypher, params} =
      DestroyEdge.build_destroy(
        EdgeAttrPerson,
        edge(),
        %{"id" => "p1"},
        "p2",
        %{src: {:tenant, "org1"}, dest: {:tenant, "org1"}},
        %{},
        :exact
      )

    assert cypher =~ "MATCH (a:EAPerson)-[r:KNOWS]->(b:EAPerson)"

    assert cypher =~
             "WHERE a.id = $src_id AND b.id = $dst AND a.tenant = $tenant AND b.tenant = $tenant_dest"

    assert cypher =~ "DELETE r RETURN r"
    assert params["src_id"] == "p1"
    assert params["dst"] == "p2"
    assert params["tenant"] == "org1"
    assert params["tenant_dest"] == "org1"
  end

  test "incoming direction flips the match pattern" do
    {cypher, _} =
      DestroyEdge.build_destroy(
        EdgeAttrPerson,
        edge(direction: :incoming),
        %{"id" => "p1"},
        "p2",
        nil,
        %{},
        :exact
      )

    assert cypher =~ "MATCH (a:EAPerson)<-[r:KNOWS]-(b:EAPerson)"
  end

  test ":both direction uses an undirected match (deletes EITHER orientation, spec §6.2)" do
    {cypher, _} =
      DestroyEdge.build_destroy(
        EdgeAttrPerson,
        edge(direction: :both),
        %{"id" => "p1"},
        "p2",
        nil,
        %{},
        :exact
      )

    # Undirected `-[r]-` matches an edge in either orientation between the two
    # PK-and-tenant-pinned endpoints; outgoing-only would miss a reverse-oriented edge.
    assert cypher =~ "MATCH (a:EAPerson)-[r:KNOWS]-(b:EAPerson) WHERE"
    refute cypher =~ "->(b:EAPerson)"
    refute cypher =~ "(a:EAPerson)<-"
  end
end
