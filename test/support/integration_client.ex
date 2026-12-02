# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Test.IntegrationClient do
  @moduledoc false
  @behaviour AshArcadic.Client

  alias Arcadic.Transport.{Grpc, HTTP}
  alias AshArcadic.Test.TestURL

  @impl true
  def transport, do: Application.get_env(:ash_arcadic, :integration_transport, HTTP)

  @impl true
  def conn do
    pass = System.get_env("ARCADIC_TEST_PASSWORD", "arcadedb_dev_password")
    database = Application.fetch_env!(:ash_arcadic, :integration_database)
    transport = transport()
    Arcadic.connect(url(transport), database, auth: {"root", pass}, transport: transport)
  end

  defp url(HTTP), do: TestURL.base()

  defp url(Grpc) do
    host = URI.parse(TestURL.base()).host
    port = "ARCADIC_TEST_GRPC_PORT" |> System.fetch_env!() |> String.to_integer()
    URI.to_string(%URI{scheme: "grpc", host: host, port: port})
  end
end
