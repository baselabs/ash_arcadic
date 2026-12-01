# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.DataLayer.VectorSearchTest do
  @moduledoc """
  DB-free unit coverage of the vector dispatch head's fail-closed decisions. The scoped/global
  EXECUTION paths (candidate-set, self-injection, neighbors) are proven live in the integration
  suite (mutation-proven); here we cover every path that SHORT-CIRCUITS before any conn/DB access:
  the reject guards and the `:tenant_required` scope decision.
  """
  use ExUnit.Case, async: true
  alias AshArcadic.Cast
  alias AshArcadic.Test.VectorDoc

  @dense %{
    kind: :dense,
    index: :embedding,
    query_vector: [1.0, 0.0, 0.0],
    k: 3,
    allow_global?: false,
    opts: []
  }

  @sparse %{
    kind: :sparse,
    index: :sparse_embedding,
    tokens_property: :tokens,
    weights_property: :weights,
    query_tokens: [1, 2, 3],
    query_weights: [0.9, 0.5, 0.2],
    k: 3,
    allow_global?: false,
    opts: []
  }

  @fulltext %{
    kind: :fulltext,
    index: :document_text,
    properties: [:name, :body],
    text_query: "fulltext canary",
    k: 3,
    allow_global?: false,
    opts: []
  }

  @hybrid %{
    kind: :hybrid,
    arms: [
      %{kind: :dense, property: :embedding, query_vector: [1.0, 0.0, 0.0], k: 3},
      %{
        kind: :sparse,
        tokens_property: :tokens,
        weights_property: :weights,
        query_tokens: [1, 2, 3],
        query_weights: [0.9, 0.5, 0.2],
        k: 3
      }
    ],
    allow_global?: false,
    opts: [fusion: :rrf, k: 3]
  }

  defp vquery(overrides) do
    struct(
      %AshArcadic.Query{
        resource: VectorDoc,
        label: "VectorDoc",
        tenant: "org_a",
        filters: [],
        vector_search: @dense
      },
      overrides
    )
  end

  defp run(query), do: AshArcadic.DataLayer.run_query(query, VectorDoc)
  defp message({:error, err}), do: Exception.message(err)

  describe "fail-closed reject guards (short-circuit before any DB access)" do
    test "a combination + vector_search fails closed (never silently one-or-the-other)" do
      result = run(vquery(combination_of: [{:union, %AshArcadic.Query{}}]))
      assert {:error, _} = result
      assert message(result) =~ "combination"
    end

    # S2 flip (Plan-2): Plan 1's fence rejected all non-dense kinds; Plan 2 accepts :sparse/:hybrid.
    # A MIS-KINDED stash (sparse KIND with dense SHAPE, no tokens_property) must now be caught by the
    # per-kind malformed guard as "malformed" — NOT dot-accessed into a KeyError that inspects+leaks
    # the query vector (B1 plan-review). Kind+shape validate together.
    test "a mis-kinded stash (sparse kind, dense shape) fails closed malformed, value-free (B1)" do
      result = run(vquery(vector_search: %{@dense | kind: :sparse}))
      assert {:error, _} = result
      assert message(result) =~ "malformed"
      # value-free: the query vector never appears in the error
      refute message(result) =~ "1.0"
    end

    test "a malformed sparse stash (missing tokens_property) is malformed — the :sparse kind IS accepted" do
      # message is "malformed" (the shape guard), NOT "unsupported kind" — proving vector_reject_kind
      # accepts :sparse and the malformed guard catches the shape.
      result = run(vquery(vector_search: Map.delete(@sparse, :tokens_property)))
      assert message(result) =~ "malformed"
    end

    test "a non-boolean allow_global? on a sparse stash fails closed malformed (CV-2)" do
      result = run(vquery(vector_search: %{@sparse | allow_global?: :yes}))
      assert message(result) =~ "malformed"
    end

    test "a non-boolean allow_global? on a hybrid stash fails closed malformed (CV-2)" do
      result = run(vquery(vector_search: %{@hybrid | allow_global?: :yes}))
      assert message(result) =~ "malformed"
    end

    test "a hybrid stash with fewer than 2 arms fails closed malformed" do
      result = run(vquery(vector_search: %{@hybrid | arms: [hd(@hybrid.arms)]}))
      assert message(result) =~ "malformed"
    end

    test "a hybrid stash with a malformed arm fails closed malformed" do
      bad_arm = %{kind: :dense, property: :embedding}
      result = run(vquery(vector_search: %{@hybrid | arms: [hd(@hybrid.arms), bad_arm]}))
      assert message(result) =~ "malformed"
    end

    test "aggregates over a vector search fail closed" do
      result = run(vquery(aggregates: [%{kind: :count}]))
      assert {:error, _} = result
      assert message(result) =~ "aggregate"
    end

    test "calculations over a vector search fail closed" do
      result = run(vquery(calculations: [:dummy]))
      assert {:error, _} = result
      assert message(result) =~ "calculation"
    end

    test "a set limit fails closed" do
      result = run(vquery(limit: 5))
      assert {:error, _} = result
      assert message(result) =~ "limit"
    end

    test "a non-zero offset fails closed" do
      assert {:error, _} = run(vquery(offset: 3))
    end
  end

  describe "scope decision (fail-closed short-circuits)" do
    test ":attribute + no tenant + allow_global? false fails closed with :tenant_required" do
      result = run(vquery(tenant: nil))
      assert {:error, _} = result
      assert message(result) =~ "tenant required"
    end

    test "a VALID sparse stash reaches scope_mode (kind+shape pass) → :tenant_required with no tenant" do
      result = run(vquery(tenant: nil, vector_search: @sparse))
      assert {:error, _} = result
      assert message(result) =~ "tenant required"
    end

    test "a valid full-text stash requires a tenant by default" do
      result = run(vquery(tenant: nil, vector_search: @fulltext))
      assert message(result) =~ "tenant required"
    end

    test "a VALID hybrid stash reaches scope_mode (kind+shape pass) → :tenant_required with no tenant" do
      result = run(vquery(tenant: nil, vector_search: @hybrid))
      assert {:error, _} = result
      assert message(result) =~ "tenant required"
    end

    test "spurious offset: 0 is treated as unset (does NOT trigger the paging reject)" do
      # offset 0 passes the paging guard, so the read reaches scope_mode; on the no-tenant path it
      # then fails at :tenant_required — proving offset 0 did NOT reject on paging grounds.
      result = run(vquery(tenant: nil, offset: 0))
      assert {:error, _} = result
      assert message(result) =~ "tenant required"
      refute message(result) =~ "limit/offset"
    end
  end

  describe "malformed stash guard (CV-2/CV-3 — the stash is public via set_context)" do
    test "malformed or mis-kinded full-text stashes fail before executing a query" do
      for malformed <- [
            @dense |> Map.put(:kind, :fulltext) |> Map.put(:text_query, @fulltext.text_query),
            Map.delete(@fulltext, :properties),
            %{@fulltext | properties: []},
            %{@fulltext | properties: [:body | {:invalid, "fulltext canary"}]},
            %{@fulltext | properties: ["fulltext canary"]},
            %{@fulltext | properties: [:body, :body]},
            %{@fulltext | text_query: %{"fulltext canary" => true}},
            %{@fulltext | text_query: ""},
            %{@fulltext | k: 0},
            %{@fulltext | allow_global?: :yes},
            %{@fulltext | opts: [ef_search: 32]},
            %{@fulltext | opts: [:limit | {:invalid, "fulltext canary"}]}
          ] do
        result = run(vquery(vector_search: malformed))
        assert message(result) =~ "malformed"
        refute message(result) =~ "fulltext canary"
      end
    end

    test "a hybrid arm with the old property shape fails closed without exposing its query" do
      old_arm = %{kind: :fulltext, property: :body, text_query: @fulltext.text_query, k: 3}
      result = run(vquery(vector_search: %{@hybrid | arms: [hd(@hybrid.arms), old_arm]}))

      assert message(result) =~ "malformed"
      refute message(result) =~ @fulltext.text_query
    end

    test "inspecting the data-layer query omits the stashed text" do
      refute vquery(vector_search: @fulltext) |> inspect() =~ @fulltext.text_query
    end

    test "a stash missing a required key fails closed" do
      malformed = %{kind: :dense, k: 3, allow_global?: false, opts: []}
      result = run(vquery(vector_search: malformed))
      assert {:error, _} = result
      assert message(result) =~ "malformed"
    end

    # Cross-vendor catch (2026-10-16): `[_ | _]` alone matches an IMPROPER list, which passed
    # this guard and crashed value-echoing (FunctionClauseError inspecting the tail) inside
    # arcadic's Enum traversal. The `length/1` guard rejects it here, value-free.
    test "an improper list in query_vector fails closed malformed, never crashes (value-free)" do
      result = run(vquery(vector_search: %{@dense | query_vector: [1.0 | %{secret: "CANARY"}]}))
      assert {:error, _} = result
      assert message(result) =~ "malformed"
      refute message(result) =~ "CANARY"
    end

    test "an improper list in sparse query_tokens fails closed malformed, never crashes" do
      result = run(vquery(vector_search: %{@sparse | query_tokens: [1 | %{secret: "CANARY"}]}))
      assert {:error, _} = result
      assert message(result) =~ "malformed"
      refute message(result) =~ "CANARY"
    end

    test "an improper list in a hybrid dense arm fails closed malformed, never crashes" do
      bad_arm = %{kind: :dense, property: :embedding, query_vector: [1.0 | %{s: "CANARY"}], k: 3}
      result = run(vquery(vector_search: %{@hybrid | arms: [bad_arm, Enum.at(@hybrid.arms, 1)]}))
      assert {:error, _} = result
      assert message(result) =~ "malformed"
      refute message(result) =~ "CANARY"
    end

    test "an improper hybrid ARMS list itself fails closed malformed, never crashes" do
      # `Enum.all?/2` in the hybrid guard body would crash on an improper arms list.
      result =
        run(vquery(vector_search: %{@hybrid | arms: [hd(@hybrid.arms) | %{evil: "CANARY"}]}))

      assert {:error, _} = result
      assert message(result) =~ "malformed"
      refute message(result) =~ "CANARY"
    end

    # Cross-vendor + same-family catch (2026-10-16): a stash that is neither a map nor nil
    # previously fell through the is_map dispatch to the ORDINARY read head — the vector
    # request (and its k bound) silently vanished. It must fail closed instead.
    test "a non-map, non-nil stash fails closed malformed (never silently an ordinary read)" do
      for junk <- ["dense", [1.0, 2.0], {:dense, :tuple}, 3] do
        result = run(vquery(vector_search: junk))

        assert {:error, _} = result,
               "a #{inspect(junk)} stash must not fall through to a plain read"

        assert message(result) =~ "malformed"
      end
    end

    test "a nil stash is an ordinary read, not malformed (nil is the no-vector-search value)" do
      # Non-multitenant VectorMockDoc on MockClient: a nil-stash query takes the ORDINARY read
      # head (whose conn resolution fails against the unreachable MockClient URL with a
      # TRANSPORT reason) — not the new malformed clause. Every non-vector unit test in this
      # suite carries an implicit nil stash too; this pins the boundary explicitly.
      query =
        struct(%AshArcadic.Query{
          resource: AshArcadic.Test.VectorMockDoc,
          label: "VectorMockDoc",
          tenant: nil,
          filters: [],
          vector_search: nil
        })

      assert {:error, err} = AshArcadic.DataLayer.run_query(query, AshArcadic.Test.VectorMockDoc)
      msg = Exception.message(err)
      refute msg =~ "malformed"
      assert msg =~ "transport"
    end

    test "a non-boolean allow_global? is rejected — cannot open a global kNN" do
      # A hand-crafted truthy non-boolean must NOT resolve to :global (CV-2).
      malformed = %{
        kind: :dense,
        index: :embedding,
        query_vector: [1.0, 0.0, 0.0],
        k: 3,
        allow_global?: "false",
        opts: []
      }

      result = run(vquery(tenant: nil, vector_search: malformed))
      assert {:error, _} = result
      assert message(result) =~ "malformed"
    end

    test "the malformed error is value-free (never echoes the query vector)" do
      malformed = %{kind: :dense, k: 3, allow_global?: false, opts: [], query_vector: [31_337.5]}
      result = run(vquery(vector_search: malformed))
      assert {:error, _} = result
      refute message(result) =~ "31337"
      refute message(result) =~ "31_337"
    end
  end

  # CV-1 (cross-vendor closeout): the self-injected :attribute predicate SERIALIZES the tenant value
  # via Cast.serialize_value — the SAME call the write path stores with and the flat read binds with.
  # The ONLY discriminator type where serialize ≠ raw ON THE WIRE is :binary, and
  # ValidateMultitenancyAttr COMPILE-FORBIDS a binary discriminator (see
  # test/data_layer/verifiers/validate_multitenancy_attr_test.exs "a binary-storage discriminator …
  # => compile error"). So CV-1's binary-collision leak is UNREACHABLE, and no non-vacuous
  # integration tripwire exists — every ALLOWED type coincides on the wire, so mutating the fix to
  # raw would red nothing live. These unit assertions pin both halves of that finding.
  describe "CV-1 tenant-value serialization parity (defensive; the leak is compile-unreachable)" do
    test "the fix produces the STORE-matching form for a :binary value (Base64, non-identity)" do
      raw = "abc"

      # If a :binary discriminator were ever allowed, the fix binds the stored Base64 form (matching
      # the write path) rather than the raw bytes — closing the raw-vs-stored mismatch/collision.
      assert Cast.serialize_value(raw, {Ash.Type.Binary, []}) == Base.encode64(raw)
      refute Cast.serialize_value(raw, {Ash.Type.Binary, []}) == raw
    end

    test "for every ALLOWED discriminator type, raw and serialized coincide on the wire (no-op)" do
      cases = [
        {"tenant-a", {Ash.Type.String, []}},
        {123, {Ash.Type.Integer, []}},
        {Decimal.new("1.50"), {Ash.Type.Decimal, []}},
        {~D[2024-01-01], {Ash.Type.Date, []}}
      ]

      for {raw, spec} <- cases do
        serialized = Cast.serialize_value(raw, spec)

        assert Jason.encode!(%{"vtenant" => serialized}) == Jason.encode!(%{"vtenant" => raw}),
               "raw and serialized #{inspect(raw)} must coincide on the wire (fix is a no-op)"
      end
    end
  end
end
