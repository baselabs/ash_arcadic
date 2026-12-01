# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Preparations.VectorSearchSparseHybridTest do
  use ExUnit.Case, async: true
  alias AshArcadic.Preparations.VectorSearch

  defmodule HybridDoc do
    use Ash.Resource,
      domain: AshArcadic.Test.Domain,
      validate_domain_inclusion?: false,
      data_layer: AshArcadic.DataLayer

    arcade do
      client(AshArcadic.Test.MockClient)
      vector_index(:embedding, dimensions: 3, similarity: :cosine)
      sparse_vector_index(:sparse_embedding, tokens: :tokens, weights: :weights)
      full_text_index(:document_text, properties: [:title, :body])
    end

    attributes do
      uuid_primary_key :id
      attribute :embedding, {:array, :float}
      attribute :tokens, {:array, :integer}
      attribute :weights, {:array, :float}
      attribute :title, :string
      attribute :body, :string
    end

    actions do
      defaults [:read]

      read :sparse_search do
        argument :query_tokens, {:array, :integer}, allow_nil?: false
        argument :query_weights, {:array, :float}, allow_nil?: false
        argument :k, :integer, allow_nil?: false
        prepare {VectorSearch, kind: :sparse, index: :sparse_embedding, group_size: 2}
      end

      read :hybrid_search do
        argument :query_vector, {:array, :float}, allow_nil?: false
        argument :query_tokens, {:array, :integer}, allow_nil?: false
        argument :query_weights, {:array, :float}, allow_nil?: false
        argument :k, :integer, allow_nil?: false

        prepare {VectorSearch,
                 kind: :hybrid, arms: [{:dense, :embedding}, {:sparse, :sparse_embedding}]}
      end

      read :fulltext_search do
        argument :text_query, :string, allow_nil?: false, sensitive?: true
        argument :k, :integer, allow_nil?: false

        prepare {VectorSearch,
                 kind: :fulltext, index: :document_text, ef_search: 32, max_distance: 0.5}
      end

      read :hybrid_fulltext_search do
        argument :query_vector, {:array, :float}, allow_nil?: false
        argument :text_query, :string, allow_nil?: false, sensitive?: true
        argument :k, :integer, allow_nil?: false

        prepare {VectorSearch,
                 kind: :hybrid,
                 arms: [{:dense, :embedding}, {:fulltext, :document_text}],
                 fusion: :dbsf}
      end

      read :sparse_bad_index do
        argument :query_tokens, {:array, :integer}, allow_nil?: false
        argument :query_weights, {:array, :float}, allow_nil?: false
        argument :k, :integer, allow_nil?: false
        prepare {VectorSearch, kind: :sparse, index: :nonexistent}
      end
    end
  end

  describe "sparse preparation" do
    test "stashes a sparse vector search with resolved tokens/weights properties" do
      query =
        Ash.Query.for_read(HybridDoc, :sparse_search, %{
          query_tokens: [1, 2, 3],
          query_weights: [0.9, 0.5, 0.2],
          k: 5
        })

      assert query.valid?
      vs = query.context[:vector_search]
      assert vs.kind == :sparse
      assert vs.index == :sparse_embedding
      assert vs.tokens_property == :tokens
      assert vs.weights_property == :weights
      assert vs.query_tokens == [1, 2, 3]
      assert vs.query_weights == [0.9, 0.5, 0.2]
      assert vs.k == 5
      assert vs.allow_global? == false
      # N1: sparse passthrough is group_by/group_size ONLY (never ef_search/max_distance).
      assert vs.opts[:group_size] == 2
      refute Keyword.has_key?(vs.opts, :ef_search)
    end

    test "an unknown sparse index fails closed, value-free" do
      query =
        Ash.Query.for_read(HybridDoc, :sparse_bad_index, %{
          query_tokens: [1],
          query_weights: [0.5],
          k: 3
        })

      refute query.valid?
      assert Enum.any?(query.errors, &(&1.field == :index))
    end

    test "a missing query_tokens arg fails closed" do
      query =
        Ash.Query.for_read(HybridDoc, :sparse_search, %{query_weights: [0.5], k: 3})

      refute query.valid?
    end
  end

  describe "full-text preparation" do
    test "preserves declared property order and excludes dense-only options" do
      query = Ash.Query.for_read(HybridDoc, :fulltext_search, %{text_query: "graph", k: 3})

      assert query.valid?

      assert query.context[:vector_search] == %{
               kind: :fulltext,
               index: :document_text,
               properties: [:title, :body],
               text_query: "graph",
               k: 3,
               allow_global?: false,
               opts: []
             }
    end

    test "rejects invalid search arguments without including their values" do
      for {args, field} <- [
            {%{k: 3}, :text_query},
            {%{k: 3, text_query: ""}, :text_query},
            {%{k: 3, text_query: %{value: "fulltext canary"}}, :text_query},
            {%{k: 0, text_query: "fulltext canary"}, :k}
          ] do
        query =
          HybridDoc
          |> Ash.Query.set_arguments(args)
          |> VectorSearch.prepare([kind: :fulltext, index: :document_text], %{})

        assert [%Ash.Error.Query.InvalidArgument{field: ^field} = error] = query.errors
        refute Exception.message(error) =~ "fulltext canary"
        refute query.context[:vector_search]
      end
    end

    test "an index of another kind cannot be searched as full text" do
      query =
        HybridDoc
        |> Ash.Query.set_arguments(%{text_query: "fulltext canary", k: 3})
        |> VectorSearch.prepare([kind: :fulltext, index: :embedding], %{})

      assert [%Ash.Error.Query.InvalidArgument{field: :index} = error] = query.errors
      assert Exception.message(error) =~ "declared `full_text_index`"
      refute Exception.message(error) =~ "fulltext canary"
    end
  end

  describe "hybrid preparation" do
    test "stashes a hybrid search with two resolved arms (dense + sparse)" do
      query =
        Ash.Query.for_read(HybridDoc, :hybrid_search, %{
          query_vector: [1.0, 0.0, 0.0],
          query_tokens: [1, 2, 3],
          query_weights: [0.9, 0.5, 0.2],
          k: 4
        })

      assert query.valid?
      vs = query.context[:vector_search]
      assert vs.kind == :hybrid
      assert length(vs.arms) == 2
      assert vs.allow_global? == false

      dense = Enum.find(vs.arms, &(&1.kind == :dense))
      sparse = Enum.find(vs.arms, &(&1.kind == :sparse))
      assert dense.property == :embedding
      assert dense.query_vector == [1.0, 0.0, 0.0]
      assert dense.k == 4
      assert sparse.tokens_property == :tokens
      assert sparse.weights_property == :weights
      assert sparse.query_tokens == [1, 2, 3]
      # fusion default rrf; k threaded to the fused output
      assert vs.opts[:fusion] == :rrf
      assert vs.opts[:k] == 4
    end

    test "stashes a hybrid full-text arm with the index's ordered properties" do
      query =
        Ash.Query.for_read(HybridDoc, :hybrid_fulltext_search, %{
          query_vector: [1.0, 0.0, 0.0],
          text_query: "graph",
          k: 3
        })

      assert query.valid?
      vs = query.context[:vector_search]
      assert vs.kind == :hybrid
      ft = Enum.find(vs.arms, &(&1.kind == :fulltext))
      assert ft.properties == [:title, :body]
      assert ft.text_query == "graph"
      assert ft.k == 3
      assert vs.opts[:fusion] == :dbsf
    end

    test "rejects bare attribute names for hybrid full-text arms" do
      query =
        HybridDoc
        |> Ash.Query.set_arguments(%{query_vector: [1.0, 0.0, 0.0], text_query: "canary", k: 3})
        |> VectorSearch.prepare(
          [kind: :hybrid, arms: [{:dense, :embedding}, {:fulltext, :body}]],
          %{}
        )

      assert [%Ash.Error.Query.InvalidArgument{field: :arms} = error] = query.errors
      assert Exception.message(error) =~ "declared `full_text_index`"
      refute Exception.message(error) =~ "canary"
      refute query.context[:vector_search]
    end

    test "a missing arg for one arm fails closed" do
      query =
        Ash.Query.for_read(HybridDoc, :hybrid_search, %{
          query_vector: [1.0, 0.0, 0.0],
          # query_tokens omitted → the sparse arm cannot resolve
          query_weights: [0.9, 0.5, 0.2],
          k: 4
        })

      refute query.valid?
    end
  end

  describe "init/1" do
    test "hybrid requires an :arms list of at least 2 arms" do
      assert {:error, _} = VectorSearch.init(kind: :hybrid, arms: [{:dense, :embedding}])
      assert {:error, _} = VectorSearch.init(kind: :hybrid)
      assert {:error, _} = VectorSearch.init(kind: :hybrid, arms: [{:dense, :embedding} | :bad])

      assert {:ok, _} =
               VectorSearch.init(
                 kind: :hybrid,
                 arms: [{:dense, :embedding}, {:fulltext, :document_text}]
               )
    end

    test "full text requires an index atom" do
      assert {:error, _} = VectorSearch.init(kind: :fulltext)
      assert {:error, _} = VectorSearch.init(kind: :fulltext, index: "document_text")
      assert {:ok, _} = VectorSearch.init(kind: :fulltext, index: :document_text)
    end

    test "sparse requires an :index atom (kind defaults to dense)" do
      assert {:error, _} = VectorSearch.init(kind: :sparse)
      assert {:ok, _} = VectorSearch.init(kind: :sparse, index: :sparse_embedding)
      # dense default preserved
      assert {:ok, _} = VectorSearch.init(index: :embedding)
    end

    test "an unknown kind fails closed" do
      assert {:error, _} = VectorSearch.init(kind: :bogus, index: :embedding)
    end
  end
end
