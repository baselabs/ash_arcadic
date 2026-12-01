# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Client do
  @moduledoc """
  Defines the callbacks that supply an `Arcadic.Conn` to an AshArcadic resource.

  Declare the implementing module with `client` in the resource's `arcade`
  block. Implement `conn/0` for a fixed connection or `conn/1` to route by
  tenant and context. The data layer prefers `conn/1` when both are available.

  Implement `transport/0` when every route uses the same transport. Return
  `Arcadic.Transport.HTTP` to advertise the `:for_update` lock.
  """

  @type routing_context :: %{tenant: term(), context: map()}

  @doc "Return a base `Arcadic.Conn`. Called per operation; `Conn` is pure data (cheap)."
  @callback conn() :: Arcadic.Conn.t()
  @doc "Return the base connection for an operation's tenant and action context."
  @callback conn(routing_context()) :: Arcadic.Conn.t()

  @doc "Declare the transport common to all routes, when it is known."
  @callback transport() :: module()

  @optional_callbacks conn: 0, conn: 1, transport: 0
end
