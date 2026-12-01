# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.DataLayer.VectorSafeCallTest do
  @moduledoc """
  DB-free coverage of `safe_vector_call` — the redaction backstop around the arcadic
  vector calls. Both failure classes under test fire BEFORE any network attempt, so the
  unreachable MockClient URL is never contacted:

  - arcadic's client-side argument validators (`require_pos_int!`/`require_list!`/
    `require_number!`/the `fusion` `enum!`) still raise value-free `ArgumentError`s on a
    CRAFTED stash (public `set_context`) whose shape passes the malformed guard but whose
    VALUES are bad (a non-number vector element, a bad `k`). The rescue converts the raise
    into a value-free `{:error, _}` instead of an uncaught crash across the callback
    boundary.
  - arcadic >= 1.2 returns a TYPED value-free `{:error, %Arcadic.Error{reason:
    :invalid_params}}` when a param value fails JSON encoding (arcadic 1.1 raised
    `Jason.EncodeError` with the offending bytes in the message). The reachable case: a
    `text_query` for a full-text search or arm is shape-guarded as binary, so a non-UTF8
    binary passes the malformed guard and reaches the encoder as a parameter.
  """
  use ExUnit.Case, async: true

  alias AshArcadic.Errors.QueryFailed
  alias AshArcadic.Test.VectorMockDoc

  @dense %{
    kind: :dense,
    index: :embedding,
    query_vector: [1.0, 0.0, 0.0],
    k: 3,
    allow_global?: false,
    opts: []
  }

  @poison_text <<0xFF, 0x00, 0x42>>

  @fulltext_poison_text %{
    kind: :fulltext,
    index: :document_text,
    properties: [:name],
    text_query: @poison_text,
    k: 3,
    allow_global?: false,
    opts: []
  }

  @hybrid_poison_text %{
    kind: :hybrid,
    arms: [
      %{kind: :dense, property: :embedding, query_vector: [1.0, 0.0, 0.0], k: 3},
      %{
        kind: :fulltext,
        properties: [:name],
        text_query: @poison_text,
        k: 3
      }
    ],
    allow_global?: false,
    opts: [fusion: :rrf]
  }

  defp vquery(vector_search) do
    struct(%AshArcadic.Query{
      resource: VectorMockDoc,
      label: "VectorMockDoc",
      tenant: nil,
      filters: [],
      vector_search: vector_search
    })
  end

  defp run(vector_search),
    do: AshArcadic.DataLayer.run_query(vquery(vector_search), VectorMockDoc)

  defp message({:error, err}), do: Exception.message(err)

  describe "client-side validator raises (ArgumentError rescued, value-free)" do
    test "a non-number element in a crafted query_vector fails closed, never crashes" do
      assert {:error, %QueryFailed{} = err} = run(%{@dense | query_vector: [:not_a_number]})
      assert message({:error, err}) =~ "vector search failed"
      # value-free: the crafted element never appears in the error
      refute message({:error, err}) =~ "not_a_number"
    end
  end

  describe "unencodable param values (arcadic >= 1.2 typed error, value-free)" do
    test "a non-UTF8 binary text_query surfaces the typed :invalid_params, value-free" do
      for stash <- [@fulltext_poison_text, @hybrid_poison_text] do
        assert {:error, %QueryFailed{} = err} = run(stash)

        msg = message({:error, err})
        assert msg =~ "invalid_params"

        refute msg =~ "255"
        refute msg =~ "0xFF"
      end
    end
  end
end
