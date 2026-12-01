# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Replicant.Error do
  @moduledoc """
  Reports a redacted failure while starting or applying PostgreSQL replication.

  The error carries a structural reason, the mirror resource, and the
  operation. See the troubleshooting guide for configuration and recovery.

  | Reason | Meaning |
  | --- | --- |
  | `:tenant_required` | The row supplies no usable tenant. |
  | `:sensitive_plaintext` | An arriving column maps to a sensitive target and is not skipped. |
  | `:empty_identity` | An upsert has missing primary-key values. |
  | `:missing_primary_key` | A delete has missing primary-key values. |
  | `:truncate_halt` | A source truncation is subject to the halt policy. |
  | `:unsupported_op` | The sink cannot apply the change operation. |
  | `:empty_index` | The sink has no registered mirrors. |
  | `:sink_failed` | The mirror operation failed. |
  | `:checkpoint_read_fault` | The pipeline could not read the checkpoint at startup. |
  | `:missing_mirror_action` | The mirror lacks a primary create or destroy action. |
  """
  use Splode.Error, fields: [:reason, :resource, :op], class: :invalid

  @type reason ::
          :tenant_required
          | :sensitive_plaintext
          | :empty_identity
          | :missing_primary_key
          | :truncate_halt
          | :unsupported_op
          | :empty_index
          | :sink_failed
          | :checkpoint_read_fault
          | :missing_mirror_action

  @type t :: %__MODULE__{
          reason: reason() | nil,
          resource: module() | nil,
          op: atom() | nil
        }

  def message(%{reason: reason, resource: resource, op: op}) do
    "ash_arcadic replicant error reason=#{reason} resource=#{inspect(resource)}" <>
      if(op, do: " op=#{inspect(op)}", else: "")
  end
end
