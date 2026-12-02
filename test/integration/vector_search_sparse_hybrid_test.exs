# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Integration.VectorSearchSparseHybridTest do
  @moduledoc """
  Live isolation coverage for sparse, full-text and hybrid search. The self-injected candidate set
  scopes standalone searches and every fusion arm.
  The dataset is engineered so the GLOBAL top-k mixes tenants (attacker "b" seeded FIRST, crowding
  the query) — so a scoped read returning only "a" is NON-VACUOUS. Mutation-proven at the tail.
  """
  use AshArcadic.Test.IntegrationCase

  require Ash.Query

  alias AshArcadic.Test.VectorDoc

  @qv [1.0, 0.0, 0.0]
  @qt [1, 2, 3]
  @qw [0.9, 0.5, 0.2]

  setup_all %{admin: admin} do
    sql = fn s -> Arcadic.command!(admin, s, %{}, language: "sql") end
    sql.("CREATE VERTEX TYPE VectorDoc")
    sql.("CREATE PROPERTY VectorDoc.id STRING")
    sql.("CREATE PROPERTY VectorDoc.org STRING")
    sql.("CREATE PROPERTY VectorDoc.name STRING")
    sql.("CREATE PROPERTY VectorDoc.status STRING")
    sql.("CREATE PROPERTY VectorDoc.score INTEGER")
    sql.("CREATE PROPERTY VectorDoc.distance STRING")
    sql.("CREATE PROPERTY VectorDoc.embedding ARRAY_OF_FLOATS")
    sql.("CREATE PROPERTY VectorDoc.tokens ARRAY_OF_INTEGERS")
    sql.("CREATE PROPERTY VectorDoc.weights ARRAY_OF_FLOATS")
    sql.("CREATE PROPERTY VectorDoc.body STRING")

    # Indexes BEFORE load (sparse retro-index caveat — vector.ex:89). dense idempotent; FT host-side.
    Arcadic.Vector.create_dense_index!(admin, "VectorDoc", "embedding", 3, similarity: :cosine)
    :ok = Arcadic.Vector.create_sparse_index(admin, "VectorDoc", "tokens", "weights")
    :ok = Arcadic.FullText.create_index(admin, "VectorDoc", "body")
    :ok = Arcadic.FullText.create_index(admin, "VectorDoc", ["name", "body"])

    # Attacker tenant "b" FIRST, clustered on every query arm (crowds the global top-k). Tenant "a"
    # spread; a3 is inactive + carries no "graph" body (for the caller-filter + FT tripwires).
    rows = [
      {"b1", "b", "active", "[1.0,0.0,0.0]", "[1,2,3]", "[0.9,0.5,0.2]", "graph database engine"},
      {"b2", "b", "active", "[0.99,0.01,0.0]", "[1,2,3]", "[0.9,0.5,0.25]",
       "graph vector engine"},
      {"a1", "a", "active", "[0.9,0.1,0.0]", "[1,2,3]", "[0.85,0.5,0.2]", "graph search node"},
      {"a2", "a", "active", "[0.5,0.5,0.0]", "[1,2,4]", "[0.6,0.5,0.4]", "graph fraud ring"},
      {"a3", "a", "inactive", "[0.0,0.0,1.0]", "[1,3,5]", "[0.5,0.5,0.5]", "vector index only"}
    ]

    for {id, org, status, emb, tk, w, body} <- rows do
      Arcadic.command!(
        admin,
        "INSERT INTO VectorDoc SET id='#{id}', org='#{org}', name='#{id}', status='#{status}', " <>
          "embedding=#{emb}, tokens=#{tk}, weights=#{w}, body=:body, score=42, distance='near'",
        %{"body" => body},
        language: "sql"
      )
    end

    Arcadic.command!(
      admin,
      "INSERT INTO VectorDoc SET id=:id, org=:org, name=:name, status=:status, score=:score, body=:body",
      %{
        "id" => "a4",
        "org" => "a",
        "name" => "headline",
        "status" => "active",
        "score" => 42,
        "body" => "news bulletin"
      },
      language: "sql"
    )

    :ok
  end

  defp search(action, args, opts) do
    VectorDoc
    |> Ash.Query.for_read(action, args)
    |> then(fn q -> if opts[:tenant], do: Ash.Query.set_tenant(q, opts[:tenant]), else: q end)
    |> Ash.read(authorize?: false)
  end

  defp orgs(rows), do: rows |> Enum.map(& &1.org) |> Enum.uniq() |> Enum.sort()

  test "rank metadata leaves the stored score and distance intact" do
    for {action, args} <- [
          {:sparse_search, %{query_tokens: @qt, query_weights: @qw, k: 2}},
          {:hybrid_search, %{query_vector: @qv, query_tokens: @qt, query_weights: @qw, k: 2}}
        ] do
      assert {:ok, [_, _] = rows} = search(action, args, tenant: "a")

      assert Enum.all?(rows, fn row ->
               row.score == 42 and row.distance == "near" and
                 is_number(row.__metadata__[:vector_score])
             end)
    end
  end

  # === Non-vacuity: the GLOBAL top-k is the attacker tenant, so scoping is a real proof ===

  test "crowding: the global sparse top-2 is the attacker tenant 'b'" do
    {:ok, rows} =
      search(:global_sparse_search, %{query_tokens: @qt, query_weights: @qw, k: 2}, [])

    assert orgs(rows) == ["b"]
  end

  test "crowding: the global dense+full-text hybrid mixes tenants" do
    {:ok, rows} =
      search(:global_hybrid_fulltext_search, %{query_vector: @qv, text_query: "graph", k: 5}, [])

    assert "b" in Enum.map(rows, & &1.org), "the unscoped FT hybrid must surface an attacker row"
  end

  # === Sparse ===

  test "T-sparse-scoped: an :attribute sparse read returns ONLY the tenant's rows + :vector_score" do
    {:ok, rows} =
      search(:sparse_search, %{query_tokens: @qt, query_weights: @qw, k: 5}, tenant: "a")

    assert Enum.all?(rows, &(&1.org == "a")),
           "cross-tenant leak: #{inspect(Enum.map(rows, & &1.org))}"

    assert Enum.all?(rows, &is_number(&1.__metadata__[:vector_score])), "missing :vector_score"
    # sparse rows rank by score, NOT distance
    refute Enum.any?(rows, &is_number(&1.__metadata__[:vector_distance]))
  end

  test "T-sparse-bypass+filter: a :bypass sparse action + caller filter is STILL tenant-scoped" do
    {:ok, rows} =
      search(:bypass_sparse_active, %{query_tokens: @qt, query_weights: @qw, k: 5}, tenant: "a")

    assert Enum.all?(rows, &(&1.org == "a")),
           "leak via :bypass sparse + filter: #{inspect(Enum.map(rows, & &1.org))}"

    assert Enum.all?(rows, &(&1.status == "active")), "caller filter dropped"
    refute "a3" in Enum.map(rows, & &1.name)
  end

  test "T-sparse-global-opt-in: allow_global? sparse spans tenants (the only path to global)" do
    {:ok, rows} =
      search(:global_sparse_search, %{query_tokens: @qt, query_weights: @qw, k: 5}, [])

    assert orgs(rows) == ["a", "b"]
  end

  # === Full-text ===

  test "standalone full-text search ranks by BM25 and preserves a stored score property" do
    args = %{text_query: "graph OR search OR node", k: 2}

    assert {:ok, [%{id: "a1", score: 42} = best, %{id: "a2", score: 42} = next]} =
             search(:fulltext_search, args, tenant: "a")

    assert is_number(best.__metadata__[:vector_score])
    assert is_number(next.__metadata__[:vector_score])
    assert best.__metadata__[:vector_score] > next.__metadata__[:vector_score]

    assert {:ok, [%{id: "a1"}]} = search(:fulltext_search, %{args | k: 1}, tenant: "a")
  end

  test "a composite full-text index searches both declared properties" do
    assert {:ok, rows} =
             search(:document_search, %{text_query: "headline OR node", k: 5}, tenant: "a")

    assert Enum.sort(Enum.map(rows, & &1.id)) == ["a1", "a4"]
    assert Enum.all?(rows, &is_number(&1.__metadata__[:vector_score]))
  end

  test "standalone full-text bypass preserves both the tenant scope and the caller filter" do
    args = %{text_query: "graph OR vector", k: 10}

    assert {:ok, global} = search(:global_fulltext_search, args, [])
    assert Enum.sort(Enum.map(global, & &1.id)) == ["a1", "a2", "a3", "b1", "b2"]

    assert {:ok, scoped} = search(:bypass_fulltext_active, args, tenant: "a")
    assert Enum.sort(Enum.map(scoped, & &1.id)) == ["a1", "a2"]
    assert {:ok, []} = search(:bypass_fulltext_active, args, tenant: "empty")
  end

  test "pattern filters restrict candidate RIDs for vector and full-text search" do
    for {action, args} <- [
          {:sparse_search, %{query_tokens: @qt, query_weights: @qw, k: 5}},
          {:fulltext_search, %{text_query: "graph", k: 5}}
        ] do
      assert {:ok, [%{id: "a1"}]} =
               VectorDoc
               |> Ash.Query.for_read(action, args)
               |> Ash.Query.filter(ilike(name, "%1"))
               |> Ash.read(tenant: "a", authorize?: false)
    end
  end

  # === Hybrid ===

  test "dense and sparse fusion returns only the tenant's rows" do
    {:ok, rows} =
      search(
        :hybrid_search,
        %{query_vector: @qv, query_tokens: @qt, query_weights: @qw, k: 5},
        tenant: "a"
      )

    assert Enum.all?(rows, &(&1.org == "a")),
           "cross-tenant leak (hybrid): #{inspect(Enum.map(rows, & &1.org))}"

    assert Enum.all?(rows, &is_number(&1.__metadata__[:vector_score])), "hybrid ranks by score"
  end

  test "the full-text arm uses the tenant-scoped candidate set" do
    {:ok, rows} =
      search(:hybrid_fulltext_search, %{query_vector: @qv, text_query: "graph", k: 5},
        tenant: "a"
      )

    assert Enum.all?(rows, &(&1.org == "a")),
           "FT-arm cross-tenant leak: #{inspect(Enum.map(rows, & &1.org))}"

    # "graph" matches b1/b2/a1/a2 globally; scoping must exclude every "b" row.
    refute Enum.any?(rows, &(&1.org == "b"))
  end

  test "the full-text arm adds tenant scope when the action bypasses it" do
    # :bypass ⇒ Ash adds NO tenant predicate; only ash_arcadic's self-injecting candidate-set scopes
    # the full-text arm. RED-capable: disabling self-injection leaks the attacker "b" rows through
    # the `@rid IN [...]`-interpolated FT arm.
    {:ok, rows} =
      search(:bypass_hybrid_fulltext_search, %{query_vector: @qv, text_query: "graph", k: 5},
        tenant: "a"
      )

    assert Enum.all?(rows, &(&1.org == "a")),
           "FT-arm leak via :bypass: #{inspect(Enum.map(rows, & &1.org))}"
  end

  test "hybrid fusion finds a composite-index match that has no vector" do
    assert {:ok, rows} =
             search(
               :bypass_hybrid_fulltext_search,
               %{query_vector: @qv, text_query: "name:headline", k: 5},
               tenant: "a"
             )

    assert %{__metadata__: %{vector_score: score}} = Enum.find(rows, &(&1.id == "a4"))
    assert is_number(score)
  end

  # === Value-free redaction (closeout: cross-vendor Codex + closeout-lens finding) ===

  test "T-valuefree: a crafted non-encodable token stash fails closed VALUE-FREE (no byte leak)" do
    # A crafted stash (public set_context) puts a non-UTF8 binary in query_tokens — it passes the
    # `[_ | _]` malformed guard but the wire encoder (Jason) would echo the offending BYTES. The
    # safe_vector_call rescue converts it to a value-free error. RED-capable: without the rescue the
    # canary bytes ("TOKCANARY…") appear in the surfaced Ash.Error.Unknown message.
    poison = <<255, "TOKCANARY7719">>

    {:error, error} =
      VectorDoc
      |> Ash.Query.for_read(:global_sparse_search, %{
        query_tokens: [1],
        query_weights: [1.0],
        k: 2
      })
      |> Ash.Query.set_context(%{
        vector_search: %{
          kind: :sparse,
          index: :sparse_embedding,
          tokens_property: :tokens,
          weights_property: :weights,
          query_tokens: [poison],
          query_weights: [1.0],
          k: 2,
          allow_global?: true,
          opts: []
        }
      })
      |> Ash.read(authorize?: false)

    msg = Exception.message(error)
    refute msg =~ "TOKCANARY7719", "poison value leaked into the error"
    refute String.contains?(msg, <<255>>), "poison byte leaked into the error"
  end

  test "T-telemetry-kind: a valid sparse read tags the span with a value-free :sparse kind" do
    ref = :telemetry_test.attach_event_handlers(self(), [[:ash_arcadic, :read, :stop]])
    {:ok, _} = search(:sparse_search, %{query_tokens: @qt, query_weights: @qw, k: 2}, tenant: "a")

    assert_receive {[:ash_arcadic, :read, :stop], ^ref, _measure, meta}
    assert meta.vector_kind == :sparse
    refute Map.has_key?(meta, :query_tokens)
  end
end
