# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.DataLayer.WriteCommandRetryTest do
  @moduledoc """
  Unit tests for the MVCC autocommit write-retry loop (`write_command/3` →
  `autocommit_write/4`): convergence on the retriable error classes, bounded
  exhaustion, non-retriable passthrough, the `write_conflict_retries` knob, and
  the session-conn bypass (conflicts surface at COMMIT, never retried here).

  Fault injection rides the transport seam arcadic's behaviour documents as this
  repo's mock seam: a conn whose `transport:` is `AshArcadic.Test.FlakyCommandTransport`,
  scripted from the process dictionary. No server involved.
  """

  use ExUnit.Case, async: true

  alias Arcadic.{Error, TransportError}
  alias AshArcadic.DataLayer
  alias AshArcadic.Errors.BackendFailed
  alias AshArcadic.Test.FlakyCommandTransport

  @conflict {:error, %Arcadic.Error{reason: :concurrent_modification}}
  @server_error {:error, %Arcadic.Error{reason: :server_error}}

  setup do
    conn =
      Arcadic.connect("http://127.0.0.1:9", "ash_arcadic_test",
        auth: {"root", "pw"},
        transport: FlakyCommandTransport
      )

    %{conn: conn}
  end

  describe "retriable classes converge (retry-then-succeed)" do
    test ":concurrent_modification — the MVCC optimistic-lock conflict", %{conn: conn} do
      FlakyCommandTransport.reset([@conflict, @conflict], {:ok, [%{"n" => 1}]})

      assert {:ok, [%{"n" => 1}]} = DataLayer.write_command(conn, "CREATE (n:Stub)", %{})
      # 2 failed attempts + the succeeding third.
      assert FlakyCommandTransport.calls() == 3
    end

    test ":server_error — the cold-start type-creation stampede class", %{conn: conn} do
      FlakyCommandTransport.reset([@server_error], {:ok, []})

      assert {:ok, []} = DataLayer.write_command(conn, "CREATE (n:Stub)", %{})
      assert FlakyCommandTransport.calls() == 2
    end

    test "every attempt rides the server-side retries budget (two-level retry design)", %{
      conn: conn
    } do
      FlakyCommandTransport.reset([@conflict], {:ok, []})

      assert {:ok, []} = DataLayer.write_command(conn, "CREATE (n:Stub)", %{})

      # The client retry is the SECOND level; the first (server-side `retries:` budget)
      # must ride every autocommit attempt, de-correlated from the client one.
      assert_received {:flaky_command, 1, :write, _request, opts}
      assert opts[:retries] == 10
      assert_received {:flaky_command, 2, :write, _request, opts}
      assert opts[:retries] == 10
    end
  end

  describe "exhaustion is bounded and returns the final error" do
    test "default: exactly 5 attempts (1 initial + 4 retries), then the error", %{conn: conn} do
      FlakyCommandTransport.reset([], @conflict)

      assert @conflict = DataLayer.write_command(conn, "CREATE (n:Stub)", %{})
      assert FlakyCommandTransport.calls() == 5
    end
  end

  describe "backend failures outside the retry classes" do
    @backend_failures [
      :aborted,
      :already_exists,
      :cursor_buffer_exceeded,
      :database_not_found,
      :failed_precondition,
      :forbidden,
      :grpc_rejected,
      :invalid_statement,
      :not_found,
      :not_idempotent,
      :parse_error,
      :partial_commit,
      :resource_exhausted,
      :timeout,
      :unauthorized
    ]

    for reason <- @backend_failures do
      test "#{reason} maps to a redacted backend failure without replay", %{conn: conn} do
        reason = unquote(reason)
        driver_error = %Error{reason: reason, message: "private value", detail: "private detail"}
        FlakyCommandTransport.reset([{:error, driver_error}])

        assert {:error, ^driver_error} = DataLayer.write_command(conn, "CREATE (n:Stub)", %{})
        assert FlakyCommandTransport.calls() == 1

        assert {:error, %BackendFailed{operation: "write", reason: message}} =
                 DataLayer.write_request_error("write", driver_error)

        assert {:error, %BackendFailed{operation: "read", reason: ^message}} =
                 DataLayer.read_request_error("read", driver_error)

        assert message == "ArcadeDB error (#{reason})"
      end
    end

    test "an unknown outcome attempts the statement exactly once", %{conn: conn} do
      driver_error = %TransportError{reason: :outcome_unknown}
      FlakyCommandTransport.reset([{:error, driver_error}], {:ok, [%{"would" => "replay"}]})

      assert {:error, ^driver_error} = DataLayer.write_command(conn, "CREATE (n:Stub)", %{})
      assert FlakyCommandTransport.calls() == 1

      assert {:error, %BackendFailed{reason: "ArcadeDB transport error (outcome_unknown)"}} =
               DataLayer.write_request_error("write", driver_error)
    end

    test "partial progress prevents a retry even with a retriable reason", %{conn: conn} do
      driver_error = %Error{
        reason: :server_error,
        batch_progress: %{partial_commit: true, vertices_created: 1, edges_created: 0}
      }

      FlakyCommandTransport.reset([{:error, driver_error}])

      assert {:error, ^driver_error} = DataLayer.write_command(conn, "CREATE (n:Stub)", %{})
      assert FlakyCommandTransport.calls() == 1
    end

    test "a confirmed duplicate reports a uniqueness error without replay", %{conn: conn} do
      driver_error = %Error{reason: :duplicate_key, message: "private value"}
      FlakyCommandTransport.reset([{:error, driver_error}])

      assert {:error, ^driver_error} = DataLayer.write_command(conn, "CREATE (n:Stub)", %{})
      assert FlakyCommandTransport.calls() == 1

      assert {:error,
              %Ash.Error.Changes.InvalidChanges{
                message: "ArcadeDB error (duplicate_key)",
                value: nil
              }} = DataLayer.write_request_error("write", driver_error)
    end
  end

  describe "the write_conflict_retries knob" do
    test "N bounds total attempts; 1 disables the client retry layer", %{conn: conn} do
      Application.put_env(:ash_arcadic, :write_conflict_retries, 2)
      # The key is unset in every config — delete (not put-back) is the correct restore.
      on_exit(fn -> Application.delete_env(:ash_arcadic, :write_conflict_retries) end)

      FlakyCommandTransport.reset([], @conflict)
      assert @conflict = DataLayer.write_command(conn, "CREATE (n:Stub)", %{})
      assert FlakyCommandTransport.calls() == 2

      Application.put_env(:ash_arcadic, :write_conflict_retries, 1)
      FlakyCommandTransport.reset([], @conflict)
      assert @conflict = DataLayer.write_command(conn, "CREATE (n:Stub)", %{})
      assert FlakyCommandTransport.calls() == 1
    end

    test "a retriable error still converges under a raised knob", %{conn: conn} do
      Application.put_env(:ash_arcadic, :write_conflict_retries, 4)
      on_exit(fn -> Application.delete_env(:ash_arcadic, :write_conflict_retries) end)

      FlakyCommandTransport.reset([@conflict, @conflict, @conflict], {:ok, []})
      assert {:ok, []} = DataLayer.write_command(conn, "CREATE (n:Stub)", %{})
      assert FlakyCommandTransport.calls() == 4
    end
  end

  describe "a session conn bypasses the autocommit retry" do
    test "conflicts surface at COMMIT — one call, no statement retry", %{conn: conn} do
      session_conn = %{conn | session_id: "stub-session-1"}
      FlakyCommandTransport.reset([], @conflict)

      assert @conflict = DataLayer.write_command(session_conn, "CREATE (n:Stub)", %{})
      assert FlakyCommandTransport.calls() == 1
      refute_received {:flaky_command, 2, _, _, _}
    end
  end
end
