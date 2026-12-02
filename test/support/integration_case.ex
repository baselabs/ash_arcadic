# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Test.IntegrationCase do
  @moduledoc """
  Base case for AshArcadic integration tests. Creates a randomized throwaway
  database (never `commercegraph`), points `IntegrationClient` at it via app env,
  and drops it on exit. `async: false` — ArcadeDB serializes one session per
  connection, and the app-env database name is process-global.
  """
  use ExUnit.CaseTemplate

  alias Arcadic.Transport.HTTP
  alias AshArcadic.Test.TestURL

  using do
    quote do
      @moduletag :integration
    end
  end

  setup_all context do
    url = TestURL.base()
    pass = System.get_env("ARCADIC_TEST_PASSWORD", "arcadedb_dev_password")
    database = "ashx_" <> Base.encode16(:crypto.strong_rand_bytes(4), case: :lower)
    admin = Arcadic.connect(url, database, auth: {"root", pass})

    :ok = Arcadic.Server.create_database!(admin, database)
    Application.put_env(:ash_arcadic, :integration_database, database)
    Application.put_env(:ash_arcadic, :integration_transport, Map.get(context, :transport, HTTP))

    on_exit(fn ->
      Application.delete_env(:ash_arcadic, :integration_transport)
      Arcadic.Server.drop_database(admin, database)
    end)

    {:ok, database: database, admin: admin}
  end
end
