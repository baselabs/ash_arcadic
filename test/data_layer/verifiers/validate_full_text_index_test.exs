# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.DataLayer.Verifiers.ValidateFullTextIndexTest do
  use ExUnit.Case, async: true
  import Spark.Test, only: [assert_dsl_error: 2, refute_dsl_errors: 1]

  alias AshArcadic.DataLayer.Info
  alias AshArcadic.FullTextIndex

  test "declares and resolves an ordered list of string and case-insensitive string properties" do
    resource = Module.concat(__MODULE__, Valid)

    refute_dsl_errors do
      define_resource(
        resource,
        quote do
          full_text_index :document_text, properties: [:title, :body]
        end
      )
    end

    assert [%FullTextIndex{name: :document_text, properties: [:title, :body]} = index] =
             Info.full_text_indexes(resource)

    assert Info.full_text_index(resource, :document_text) == index
    assert Info.full_text_index(resource, :body) == nil
  end

  test "rejects empty, repeated, undeclared, non-stored, sensitive, and non-string properties" do
    for {suffix, properties, message} <- [
          {Empty, [], "requires at least one property"},
          {Repeated, [:title, :title], "distinct properties"},
          {Undeclared, [:body, :unknown], "not a declared attribute"},
          {Calculation, [:computed_title], "not a declared attribute"},
          {Aggregate, [:post_count], "not a declared attribute"},
          {Skipped, [:unstored], "is in `skip`"},
          {Sensitive, [:classified], "is `sensitive`"},
          {WrongType, [:count], "must have type `:string` or `:ci_string`"},
          {Array, [:tags], "must have type `:string` or `:ci_string`"}
        ] do
      error =
        assert_dsl_error %Spark.Error.DslError{path: [:arcade, :full_text_index]} do
          define_resource(
            Module.concat(__MODULE__, suffix),
            quote do
              full_text_index :document_text, properties: unquote(properties)
            end
          )
        end

      assert error.message =~ message
    end
  end

  test "rejects names shared with another full-text or dense index" do
    for {suffix, other_index} <- [
          {Duplicate, quote(do: full_text_index(:embedding, properties: [:title]))},
          {DenseCollision, quote(do: vector_index(:embedding, dimensions: 3))}
        ] do
      error =
        assert_dsl_error %Spark.Error.DslError{path: [:arcade, :full_text_index]} do
          define_resource(
            Module.concat(__MODULE__, suffix),
            quote do
              unquote(other_index)
              full_text_index :embedding, properties: [:body]
            end
          )
        end

      assert error.message =~ "duplicate name"
    end
  end

  test "both verifiers reject a name shared between sparse and full-text indexes" do
    for kind <- [:full_text_index, :sparse_vector_index] do
      error =
        assert_dsl_error %Spark.Error.DslError{path: [:arcade, ^kind]} do
          define_resource(
            Module.concat(__MODULE__, kind),
            quote do
              sparse_vector_index :shared, tokens: :tokens, weights: :embedding
              full_text_index :shared, properties: [:body]
            end
          )
        end

      assert error.message =~ "index names must be unique"
    end
  end

  defp define_resource(module, indexes) do
    body =
      quote do
        use Ash.Resource,
          domain: AshArcadic.Test.Domain,
          validate_domain_inclusion?: false,
          data_layer: AshArcadic.DataLayer

        arcade do
          client(AshArcadic.Test.MockClient)
          label(:FullTextTestDoc)
          skip([:unstored])
          sensitive([:classified])
          unquote(indexes)
        end

        attributes do
          attribute :id, :string, primary_key?: true, allow_nil?: false
          attribute :title, :string
          attribute :body, :ci_string
          attribute :unstored, :string
          attribute :classified, :binary
          attribute :count, :integer
          attribute :tags, {:array, :string}
          attribute :tokens, {:array, :integer}
          attribute :embedding, {:array, :float}
        end

        calculations do
          calculate :computed_title, :string, expr("computed")
        end

        relationships do
          has_many :posts, AshArcadic.Test.RelPost, destination_attribute: :author_id
        end

        aggregates do
          count :post_count, :posts
        end

        actions do
          defaults [:read]
        end
      end

    Module.create(module, body, Macro.Env.location(__ENV__))
  end
end
