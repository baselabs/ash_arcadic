# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.DataLayer.EncodeGateTest do
  use ExUnit.Case, async: true

  require Ash.Query
  alias AshArcadic.DataLayer, as: DL
  alias AshArcadic.Errors.BackendFailed
  alias AshArcadic.Errors.CreateFailed
  alias AshArcadic.Errors.UpdateFailed
  alias AshArcadic.Test.EncodeDoc
  alias AshArcadic.Test.MockClient

  # A raw non-UTF8 binary nested in a :map value. serialize_value/2 leaves it
  # verbatim (only TOP-LEVEL binaries are base64'd), so it reaches the JSON encoder
  # at the wire. Without the pre-gate, the failure surfaces only there: a typed
  # value-free `:invalid_params` under arcadic >= 1.2, or (arcadic 1.1) a raised
  # `Jason.EncodeError` whose message embeds the bytes — a value leak (AGENTS.md
  # Rule 4) AND an uncaught crash across the callback boundary. The gate returns a
  # value-free {:error, _} naming the attribute instead.
  @poison %{"k" => <<0xFF, 0x00, 0x42>>}

  # The sentinel byte 0xFF renders as "255" in the raised Jason message; a
  # value-free reason names only the attribute and never contains it.
  defp value_free?(reason) do
    msg = inspect(reason)
    not String.contains?(msg, "255") and not String.contains?(msg, "0xFF")
  end

  test "ordinary HTTP queries use Arcadic's typed parameter validation" do
    conn = MockClient.conn()

    assert {:error, %Arcadic.Error{reason: :invalid_params} = error} =
             DL.query_rows(conn, "RETURN $p", %{"p" => @poison})

    assert value_free?(Exception.message(error))
  end

  test "a lock query rejects unencodable parameters before opening a transaction session" do
    query = %AshArcadic.Query{
      resource: EncodeDoc,
      label: :EncodeDoc,
      lock: :for_update,
      params: %{"poison" => @poison}
    }

    assert {:ok, {:error, %AshArcadic.Errors.QueryFailed{} = error}} =
             DL.transaction(EncodeDoc, fn -> DL.run_query(query, EncodeDoc) end)

    assert error.reason =~ "not JSON-encodable"
    assert value_free?(error.reason)
  end

  test "create fails closed value-free (no Jason raise, no bytes in the message)" do
    cs = %Ash.Changeset{resource: EncodeDoc, attributes: %{id: "e1", data: @poison}}
    assert {:error, %CreateFailed{} = err} = DL.create(EncodeDoc, cs)
    assert err.reason =~ "data"
    assert value_free?(err.reason)
  end

  test "upsert fails closed value-free on a nested non-encodable binary" do
    cs = %Ash.Changeset{resource: EncodeDoc, attributes: %{id: "e1", data: @poison}}
    assert {:error, %CreateFailed{} = err} = DL.upsert(EncodeDoc, cs, [:id])
    assert err.reason =~ "data"
    assert value_free?(err.reason)
  end

  test "update fails closed value-free on a nested non-encodable binary" do
    cs = %Ash.Changeset{
      resource: EncodeDoc,
      data: %EncodeDoc{id: "e1"},
      attributes: %{data: @poison}
    }

    assert {:error, %UpdateFailed{} = err} = DL.update(EncodeDoc, cs)
    assert err.reason =~ "data"
    assert value_free?(err.reason)
  end

  test "bulk_create fails closed value-free on a nested non-encodable binary" do
    cs = %Ash.Changeset{resource: EncodeDoc, attributes: %{id: "e1", data: @poison}}

    assert {:error, %CreateFailed{} = err} =
             DL.bulk_create(EncodeDoc, [cs], %{return_records?: true})

    assert err.reason =~ "data"
    assert value_free?(err.reason)
  end

  # Bulk UPSERT is a NEW wire surface (Slice 9 Plan 2): run_bulk_upsert gates the whole `%{"rows" =>
  # rows}` param at line 1629 BEFORE bulk_conn, so the poison never reaches the wire. The gate keys on
  # the top-level param ("rows"), so the reason names it rather than "data" — the anchor is the
  # value-free encode-gate signature, not the attribute name. Deleting that encode_gate line lets the
  # poison reach the wire → the generic typed encode error (no attribute diagnosis) → RED.
  test "bulk upsert fails closed value-free on a nested non-encodable binary (new wire surface)" do
    cs = %Ash.Changeset{resource: EncodeDoc, attributes: %{id: "e1", data: @poison}}

    assert {:error, %CreateFailed{} = err} =
             DL.bulk_create(EncodeDoc, [cs], %{
               upsert?: true,
               upsert_keys: [:id],
               return_records?: true
             })

    assert err.reason =~ "not JSON-encodable"
    assert value_free?(err.reason)
  end

  # update_many is the OTHER new wire surface: emit_update_many gates the COMPLETE params map at
  # line 2565 before Arcadic.command. Non-multitenant EncodeDoc on MockClient resolves the write conn
  # (passthrough) but never touches the DB — the gate fires first. Deleting that encode_gate line lets
  # the poison reach the wire → the generic typed encode error (no attribute diagnosis) → RED.
  test "update_many fails closed value-free on a nested non-encodable binary (new wire surface)" do
    cs = %Ash.Changeset{
      resource: EncodeDoc,
      data: %EncodeDoc{id: "e1"},
      attributes: %{data: @poison},
      atomics: [],
      filter: nil
    }

    assert {:error, %UpdateFailed{} = err} =
             DL.update_many(EncodeDoc, [cs], %{
               tenant: nil,
               return_records?: true,
               calculations: []
             })

    assert err.reason =~ "not JSON-encodable"
    assert value_free?(err.reason)
  end

  # Positive control: an encodable :map value must pass the gate and proceed to the
  # write path and reach MockClient's unreachable transport.
  test "an encodable :map value passes the gate (reaches the write path)" do
    cs = %Ash.Changeset{resource: EncodeDoc, attributes: %{id: "e1", data: %{"k" => "ok"}}}

    assert {:error, %BackendFailed{operation: "ArcadeDB create", reason: reason}} =
             DL.create(EncodeDoc, cs)

    assert reason =~ "ArcadeDB transport error"
  end

  # The poisoned-filter-literal class (review catch): every OTHER write constructor gates
  # the changeset-filter/PK wire params; single-row update and destroy historically gated
  # only the changed attributes (update) or nothing (destroy). Ash's :string cast accepts
  # a non-UTF8 binary, and a raw binary nested in a :map filter literal survives canonical
  # encoding — without these gates the poison rode the WHERE params to the wire.
  describe "changeset-filter params are gated on the single-row write paths" do
    test "update gates the filter-literal params (poisoned :map filter, value-free)" do
      filter = Ash.Query.filter(EncodeDoc, data == ^@poison).filter

      cs = %Ash.Changeset{
        resource: EncodeDoc,
        data: %EncodeDoc{id: "e1"},
        attributes: %{data: %{"k" => "ok"}},
        filter: filter
      }

      assert {:error, %UpdateFailed{} = err} = DL.update(EncodeDoc, cs)
      assert err.reason =~ "not JSON-encodable"
      assert value_free?(err.reason)
    end

    test "destroy gates the PK + filter-literal params (poisoned :map filter, value-free)" do
      filter = Ash.Query.filter(EncodeDoc, data == ^@poison).filter
      cs = %Ash.Changeset{resource: EncodeDoc, data: %EncodeDoc{id: "e1"}, filter: filter}

      assert {:error, %AshArcadic.Errors.QueryFailed{} = err} = DL.destroy(EncodeDoc, cs)
      assert err.reason =~ "not JSON-encodable"
      assert value_free?(err.reason)
    end

    test "a clean changeset filter on update still reaches the write path (no blanket reject)" do
      filter = Ash.Query.filter(EncodeDoc, id == "e1").filter

      cs = %Ash.Changeset{
        resource: EncodeDoc,
        data: %EncodeDoc{id: "e1"},
        attributes: %{data: %{"k" => "ok"}},
        filter: filter
      }

      assert {:error, %BackendFailed{operation: "ArcadeDB update", reason: reason}} =
               DL.update(EncodeDoc, cs)

      assert reason =~ "ArcadeDB transport error"
    end
  end
end
