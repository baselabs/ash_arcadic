# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.ReplicantCheckpoint do
  @moduledoc """
  Defines the resource that stores one durable integer LSN per replication slot.

      use AshArcadic.ReplicantCheckpoint,
        domain: MyApp.Graph,
        client: MyApp.GraphClient

  Use a client that resolves to the same database as the mirror resources
  so their writes and the checkpoint update share a transaction.
  """

  @doc false
  defmacro __using__(opts) do
    domain = Keyword.fetch!(opts, :domain)
    client = Keyword.fetch!(opts, :client)

    quote do
      use Ash.Resource,
        domain: unquote(domain),
        data_layer: AshArcadic.DataLayer,
        authorizers: [Ash.Policy.Authorizer]

      arcade do
        label(:ReplicantCheckpoint)
        client(unquote(client))
      end

      attributes do
        attribute :slot_name, :string do
          primary_key? true
          allow_nil? false
        end

        # `Replicant.lsn/0` is a non_neg_integer (uint64) watermark. Stored and gated
        # as an INTEGER, never :string — a :string store + the `<=` replay gate
        # compares integer-to-binary lexicographically and would silently apply
        # nothing (or apply out of order) for multi-digit LSNs (Ch5/D8).
        attribute :last_commit_lsn, :integer do
          allow_nil? false
        end

        update_timestamp :updated_at
      end

      identities do
        identity :unique_slot, [:slot_name]
      end

      actions do
        defaults [:read]

        create :upsert do
          upsert? true
          upsert_identity :unique_slot
          accept [:slot_name, :last_commit_lsn]
        end
      end

      policies do
        policy always() do
          forbid_if always()
        end
      end

      @doc """
      The durably-applied `last_commit_lsn` watermark for `slot_name`, or `nil` when
      no checkpoint row exists yet for that slot — the never-applied case. T5's replay
      gate (`is_integer(stored) and lsn <= stored`) must APPLY on `nil`, not skip, so
      this never defaults a missing row to `0`/`""`. Bypasses the seam-lock with
      `authorize?: false` — this IS the seam.
      """
      @spec for_slot(String.t()) :: integer() | nil
      def for_slot(slot_name) do
        __MODULE__
        |> Ash.get!(slot_name, authorize?: false, not_found_error?: false)
        |> case do
          nil -> nil
          checkpoint -> checkpoint.last_commit_lsn
        end
      end

      @doc """
      Upserts the checkpoint row for `slot_name` to `last_commit_lsn`. Bypasses the
      seam-lock with `authorize?: false` — this IS the seam. Called from inside the
      apply transaction (T5): passes no options that would open a separate
      connection, so the write joins the enclosing `Ash.transaction` session and
      commits atomically with the mirrored data.
      """
      @spec upsert_lsn(String.t(), integer()) :: :ok
      def upsert_lsn(slot_name, last_commit_lsn) do
        __MODULE__
        |> Ash.Changeset.for_create(
          :upsert,
          %{slot_name: slot_name, last_commit_lsn: last_commit_lsn},
          authorize?: false
        )
        |> Ash.create!()

        :ok
      end
    end
  end
end
