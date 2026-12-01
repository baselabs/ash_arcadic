# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.DataLayer.Verifiers.ValidateGraphOptionsTest do
  use ExUnit.Case, async: true

  import Spark.Test, only: [assert_dsl_error: 2]

  test "a traversal relationship rejects misspelled options at its declaration" do
    error =
      assert_dsl_error %Spark.Error.DslError{path: [:relationships, :linked, :manual]} do
        defmodule MisspelledTraversal do
          use Ash.Resource,
            domain: AshArcadic.Test.Domain,
            validate_domain_inclusion?: false,
            data_layer: AshArcadic.DataLayer

          arcade do
            client(AshArcadic.Test.MockClient)
          end

          attributes do
            uuid_primary_key :id
          end

          relationships do
            has_many :linked, __MODULE__ do
              manual(
                {AshArcadic.ManualRelationships.Traverse,
                 edge_label: :LINK, max_depth: 1, per_source_limt: 2}
              )
            end
          end

          actions do
            defaults [:read]
          end
        end
      end

    assert error.message =~ "invalid traversal options"
    assert to_string(:erl_anno.file(error.location)) == __ENV__.file
  end

  test "an edge change rejects a destination argument the action never declared" do
    error =
      assert_dsl_error %Spark.Error.DslError{path: [:actions, :link, :change]} do
        defmodule MisspelledDestination do
          use Ash.Resource,
            domain: AshArcadic.Test.Domain,
            validate_domain_inclusion?: false,
            data_layer: AshArcadic.DataLayer

          arcade do
            client(AshArcadic.Test.MockClient)
            edge :links, label: :LINK, destination: __MODULE__
          end

          attributes do
            uuid_primary_key :id
          end

          actions do
            update :link do
              require_atomic? false
              argument :author_id, :uuid
              change {AshArcadic.Changes.CreateEdge, edge: :links, to: :author_ids}
            end
          end
        end
      end

    assert error.message =~ "must name a declared action argument"
    assert to_string(:erl_anno.file(error.location)) == __ENV__.file
  end

  test "edge changes reject undeclared options" do
    for module <- [AshArcadic.Changes.CreateEdge, AshArcadic.Changes.DestroyEdge] do
      assert {:error, "invalid edge change options"} =
               module.init(edge: :links, to: :destination, extra: "private-value")
    end
  end
end
