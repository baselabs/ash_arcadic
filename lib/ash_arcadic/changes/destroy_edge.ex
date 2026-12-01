# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Changes.DestroyEdge do
  @moduledoc """
  Ash change that removes a graph edge from the action's record to a destination
  named by an argument, after the vertex write, inside the action's transaction.

      change {AshArcadic.Changes.DestroyEdge, edge: :author, to: :author_id}

  An edge that matched nothing (already gone or out of the source's tenant scope)
  returns `Ash.Error.Changes.StaleRecord` so Ash rolls the vertex back; DB errors
  are redacted. nil/empty `to:` removes no edge and the action still succeeds.
  """
  use Ash.Resource.Change

  alias Ash.Error.Changes.InvalidRelationship
  alias Ash.Error.Changes.StaleRecord
  alias Ash.Resource.Info, as: ResourceInfo
  alias AshArcadic.Changes.EdgeCypher
  alias AshArcadic.DataLayer
  alias AshArcadic.Identifier
  alias AshArcadic.Telemetry

  @impl true
  def init(opts), do: EdgeCypher.change_options(opts)

  @impl true
  def change(changeset, opts, _context) do
    Ash.Changeset.after_action(changeset, fn changeset, record ->
      run(changeset, record, opts)
    end)
  end

  @doc false
  def run(changeset, record, opts) do
    resource = changeset.resource
    start = %{resource: resource, multitenancy: ResourceInfo.multitenancy_strategy(resource)}

    Telemetry.span(:destroy_edge, start, fn ->
      edge = EdgeCypher.fetch_edge!(resource, Keyword.fetch!(opts, :edge))
      dest_ids = List.wrap(Ash.Changeset.get_argument(changeset, Keyword.fetch!(opts, :to)))

      result =
        if dest_ids == [] do
          # Empty `to:` removes no edge and succeeds (the documented contract) — BEFORE
          # tenant resolution, so a destination-only-:attribute edge with no tenant and an
          # empty list does not fail (delta-review catch 2026-10-16).
          {:ok, record}
        else
          destroy_edges(changeset, record, resource, edge, dest_ids)
        end

      {result,
       %{
         destination_count: length(dest_ids),
         direction: edge.direction,
         tenant?: not is_nil(changeset.to_tenant),
         in_transaction?: AshArcadic.Transaction.in_transaction?(),
         result: Telemetry.result_tag(result)
       }}
    end)
  end

  defp destroy_edges(changeset, record, resource, edge, dest_ids) do
    with {:ok, tenant} <- EdgeCypher.tenant_spec(resource, edge, changeset),
         {:ok, props} <- EdgeCypher.properties(changeset, %{edge | properties: edge.identity}),
         {:ok, identity} <- EdgeCypher.identity(changeset, edge, props, tenant),
         {:ok, conn} <- DataLayer.write_conn(resource, changeset) do
      src_key = EdgeCypher.source_key(resource, record)
      serialized = EdgeCypher.serialize_destination_ids(edge.destination, dest_ids)
      destroy_all(conn, record, serialized, resource, edge, src_key, tenant, identity)
    else
      {:error, :transaction_begin_failed} ->
        DataLayer.transaction_begin_failure()

      {:error, reason} ->
        {:error,
         InvalidRelationship.exception(
           relationship: edge.name,
           message: EdgeCypher.conn_reason(reason)
         )}
    end
  end

  # One edge removed per destination id, halting (and returning the error so Ash
  # rolls the vertex back) on the first failed or 0-row delete. The loop runs inside
  # the action transaction, so a mid-list halt rolls all prior removals back.
  defp destroy_all(conn, record, dest_ids, resource, edge, src_key, tenant, identity) do
    Enum.reduce_while(dest_ids, {:ok, record}, fn dest_id, {:ok, rec} ->
      case destroy_one(conn, resource, edge, src_key, dest_id, tenant, identity) do
        {:ok, _} -> {:cont, {:ok, rec}}
        {:error, _} = err -> {:halt, err}
      end
    end)
  end

  defp destroy_one(conn, resource, edge, src_key, dest_id, tenant, identity) do
    {cypher, params} = build_destroy(resource, edge, src_key, dest_id, tenant, identity, :exact)

    # Rule-4 full-param encode-gate BEFORE the command (spec §6.3 — the gate runs before
    # EVERY edge command, create AND destroy): an unencodable param (e.g. a raw non-UTF8
    # binary destination id) must fail closed value-free, never surface at the wire —
    # arcadic >= 1.2 answers only a generic typed `:invalid_params` there (arcadic 1.1
    # raised `Jason.EncodeError` with the bytes in the message).
    case EdgeCypher.encode_gate(params) do
      {:error, key} ->
        {:error,
         InvalidRelationship.exception(
           relationship: edge.name,
           message: EdgeCypher.encode_reason(key)
         )}

      :ok ->
        run_destroy(conn, cypher, params, resource, edge, src_key, dest_id)
    end
  end

  # Count-decode: [_|_] echoes `<deleted>` per removed edge (E3) → :ok; [] → the
  # WHERE matched nothing → StaleRecord (fail-closed). Never row_to_attrs the echo.
  defp run_destroy(conn, cypher, params, resource, edge, src_key, dest_id) do
    case DataLayer.write_command(conn, cypher, params) do
      {:ok, [_, _ | _]} when edge.identity != [] ->
        edge_write_error(edge, "edge identity matched multiple relationships")

      {:ok, [_ | _]} ->
        {:ok, :destroyed}

      {:ok, []} ->
        {:error, StaleRecord.exception(resource: resource, filter: redacted(src_key, dest_id))}

      {:error, error} ->
        DataLayer.write_request_error("ArcadeDB edge delete", error)
    end
  end

  @doc false
  # Pure builder — unit-tested. Sets no properties (a delete); RETURN column is `r`.
  # Scopes BOTH endpoints in the WHERE (via the SAME EdgeCypher source_where/tenant_where
  # as CreateEdge) so the delete's tenant/identifier clauses cannot diverge from the
  # create's.
  def build_destroy(resource, edge, src_key, dest_id, tenant, identity, placement) do
    src_label = EdgeCypher.validated_label(resource)
    dest_label = EdgeCypher.validated_label(edge.destination)
    edge_label = Identifier.validate!(edge.label)
    dest_pk = EdgeCypher.destination_pk!(edge.destination)

    {src_where, src_params} = EdgeCypher.source_where(src_key)
    {tenant_where, tenant_params} = EdgeCypher.tenant_where(tenant)

    {identity_pattern, identity_params} = EdgeCypher.identity_pattern(edge, identity, tenant)

    pattern =
      case edge.direction do
        :incoming ->
          "(a:#{src_label})<-[r:#{edge_label}#{identity_pattern}]-(b:#{dest_label})"

        # Unkeyed :both retains the undirected match. A keyed exact delete
        # uses the outgoing orientation that CreateEdge writes for :both.
        :both when placement == :exact and edge.identity == [] ->
          "(a:#{src_label})-[r:#{edge_label}#{identity_pattern}]-(b:#{dest_label})"

        _ ->
          "(a:#{src_label})-[r:#{edge_label}#{identity_pattern}]->(b:#{dest_label})"
      end

    endpoints = "#{src_where} AND b.#{dest_pk} = $dst"
    endpoints = if placement == :previous, do: "NOT (#{endpoints})", else: endpoints

    delete =
      if placement == :exact and edge.identity != [] do
        "WITH collect(DISTINCT r) AS matches WHERE size(matches) = 1 UNWIND matches AS r DELETE r RETURN r"
      else
        "DELETE r RETURN r"
      end

    cypher = "MATCH #{pattern} WHERE #{endpoints}#{tenant_where} #{delete}"

    params =
      src_params
      |> Map.put("dst", dest_id)
      |> Map.merge(tenant_params)
      |> Map.merge(identity_params)

    {cypher, params}
  end

  @doc false
  def remove_previous(conn, resource, edge, src_key, dest_id, tenant, identity) do
    {cypher, params} =
      build_destroy(resource, edge, src_key, dest_id, tenant, identity, :previous)

    case EdgeCypher.encode_gate(params) do
      :ok -> delete_previous(conn, cypher, params, edge)
      {:error, key} -> edge_write_error(edge, EdgeCypher.encode_reason(key))
    end
  end

  defp delete_previous(conn, cypher, params, edge) do
    case DataLayer.write_command(conn, cypher, params) do
      {:ok, [_, _ | _]} -> edge_write_error(edge, "edge key has multiple previous placements")
      {:ok, _rows} -> :ok
      {:error, error} -> DataLayer.write_request_error("ArcadeDB edge relocation", error)
    end
  end

  defp edge_write_error(edge, message) do
    {:error, InvalidRelationship.exception(relationship: edge.name, message: message)}
  end

  # Rule-4: carry PK field NAMES only (values may be PII/ciphertext).
  defp redacted(src_key, _dest_id) do
    src_key |> Map.keys() |> Map.new(&{&1, "<redacted>"}) |> Map.put("dst", "<redacted>")
  end
end
