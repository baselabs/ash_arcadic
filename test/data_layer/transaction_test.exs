# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.TransactionTest do
  use ExUnit.Case, async: true

  alias Ash.Error.Changes.InvalidChanges
  alias AshArcadic.Errors.BackendFailed
  alias AshArcadic.Transaction

  setup do
    on_exit(fn -> Transaction.clear() end)
    :ok
  end

  describe "marker + session primitives" do
    test "in_transaction? is false until begin_marker, true after, false after clear" do
      refute Transaction.in_transaction?()
      assert :ok = Transaction.begin_marker()
      assert Transaction.in_transaction?()
      assert :ok = Transaction.clear()
      refute Transaction.in_transaction?()
    end

    test "session/0 is nil until put_session, then round-trips, then nil after clear" do
      conn = %Arcadic.Conn{base_url: "u", database: "t_a", auth: {"root", "pw"}, session_id: "s1"}
      assert Transaction.session() == nil
      assert :ok = Transaction.put_session(conn)
      assert Transaction.session() == conn
      Transaction.clear()
      assert Transaction.session() == nil
    end

    test "rollback_throw/1 throws the module-specific tagged tuple" do
      caught =
        try do
          Transaction.rollback_throw(:abort)
        catch
          :throw, value -> value
        end

      assert caught == {:ash_arcadic_rollback, :abort}
    end
  end

  describe "resolve_conn/2 — session open, reuse, and the cross-DB guard" do
    setup do
      base = fn db ->
        Arcadic.connect("http://127.0.0.1:41478", db,
          auth: {"root", "pw"},
          transport: AshArcadic.Test.StubTransport
        )
      end

      %{base: base}
    end

    test "no marker: passthrough for both modes (no begin)", %{base: base} do
      conn = base.("t_a")
      assert {:ok, ^conn} = AshArcadic.Transaction.resolve_conn(conn, :write)
      assert {:ok, ^conn} = AshArcadic.Transaction.resolve_conn(conn, :read)
      refute_received {:stub_transport, :begin}
    end

    test "marker + first write: opens the session, stashes it, returns the session conn", %{
      base: base
    } do
      AshArcadic.Transaction.begin_marker()
      assert {:ok, session} = AshArcadic.Transaction.resolve_conn(base.("t_a"), :write)
      assert session.session_id == "stub-session-1"
      assert session.database == "t_a"
      assert AshArcadic.Transaction.session() == session
      assert_received {:stub_transport, :begin}
    end

    test "marker + write on the SAME database reuses the session (no second begin)", %{base: base} do
      AshArcadic.Transaction.begin_marker()
      {:ok, session} = AshArcadic.Transaction.resolve_conn(base.("t_a"), :write)
      assert_received {:stub_transport, :begin}
      assert {:ok, ^session} = AshArcadic.Transaction.resolve_conn(base.("t_a"), :write)
      refute_received {:stub_transport, :begin}
    end

    # TRIPWIRE: a write resolving a DIFFERENT database than the open session must FAIL
    # CLOSED — an ArcadeDB session is single-database. Non-vacuous: without the guard the
    # second write would run on a fresh non-session conn (split-brain, non-atomic).
    test "marker + write on a DIFFERENT database fails closed", %{base: base} do
      AshArcadic.Transaction.begin_marker()
      {:ok, _session} = AshArcadic.Transaction.resolve_conn(base.("t_a"), :write)

      assert {:error, :cross_database_transaction} =
               AshArcadic.Transaction.resolve_conn(base.("t_b"), :write)
    end

    test "same database on another host, port, scheme or transport is a different route", %{
      base: base
    } do
      Transaction.begin_marker()
      conn = base.("t_a")
      assert {:ok, _session} = Transaction.resolve_conn(conn, :write)

      for other <- [
            %{conn | base_url: "http://localhost:41478"},
            %{conn | base_url: "http://127.0.0.1:41479"},
            %{conn | base_url: "https://127.0.0.1:41478"},
            %{conn | transport: Arcadic.Transport.HTTP}
          ] do
        assert {:error, :cross_route_transaction} = Transaction.resolve_conn(other, :write)
        assert {:ok, ^other} = Transaction.resolve_conn(other, :read)
      end
    end

    test "a session is pinned to the host that opened it", %{base: base} do
      Transaction.begin_marker()
      conn = %{base.("t_a") | hosts: ["http://localhost:2481"]}

      assert {:ok, %Arcadic.Conn{hosts: [], session_id: "stub-session-1"} = session} =
               Transaction.resolve_conn(conn, :write)

      assert session.base_url == conn.base_url
      assert {:ok, ^session} = Transaction.resolve_conn(conn, :read)
    end

    test "marker + read on the SAME database reuses the session (read-own-writes)", %{base: base} do
      AshArcadic.Transaction.begin_marker()
      {:ok, session} = AshArcadic.Transaction.resolve_conn(base.("t_a"), :write)
      assert {:ok, ^session} = AshArcadic.Transaction.resolve_conn(base.("t_a"), :read)
    end

    test "marker + read on a DIFFERENT database runs on its own conn (not fail-closed)", %{
      base: base
    } do
      AshArcadic.Transaction.begin_marker()
      {:ok, _session} = AshArcadic.Transaction.resolve_conn(base.("t_a"), :write)
      other = base.("t_b")
      assert {:ok, ^other} = AshArcadic.Transaction.resolve_conn(other, :read)
    end

    test "marker + read BEFORE any write runs on the base conn (no session opened)", %{base: base} do
      AshArcadic.Transaction.begin_marker()
      conn = base.("t_a")
      assert {:ok, ^conn} = AshArcadic.Transaction.resolve_conn(conn, :read)
      refute_received {:stub_transport, :begin}
      assert AshArcadic.Transaction.session() == nil
    end

    test "begin failure maps to a value-free :transaction_begin_failed", %{base: base} do
      on_exit(fn -> Process.delete(:stub_begin_result) end)
      Process.put(:stub_begin_result, {:error, %Arcadic.Error{reason: :server_error}})
      AshArcadic.Transaction.begin_marker()

      assert {:error, :transaction_begin_failed} =
               AshArcadic.Transaction.resolve_conn(base.("t_a"), :write)
    end
  end

  # A MockClient-backed :context resource — MockClient.conn/0 builds a pure %Arcadic.Conn{}
  # with NO server call (mirrors WriteResolutionTest.ContextRes), so this unit suite never
  # hits IntegrationClient's System.fetch_env! (which would raise without ARCADIC_TEST_URL).
  # Do NOT use AshArcadic.Test.ContextDoc here — it is IntegrationClient-backed.
  defmodule TxContextRes do
    use Ash.Resource, domain: nil, data_layer: AshArcadic.DataLayer

    arcade do
      client(AshArcadic.Test.MockClient)
    end

    attributes do
      uuid_primary_key(:id)
    end

    multitenancy do
      strategy(:context)
    end
  end

  describe "write_conn/read_conn are session-aware (cross-DB guard folded in)" do
    alias AshArcadic.DataLayer, as: DL

    setup do
      on_exit(fn -> AshArcadic.Transaction.clear() end)
      :ok
    end

    # TRIPWIRE: inside a transaction whose session is open on tenant "acme"'s database, a
    # write for tenant "other" (a DIFFERENT database) must fail closed value-free — never
    # a silent unscoped write on a fresh conn. Non-vacuous: without the guard, write_conn
    # returns {:ok, base_conn_for_other} and the write escapes the session.
    test "a cross-database write inside a transaction fails closed" do
      AshArcadic.Transaction.begin_marker()
      # Stash a session opened on tenant "acme"'s database (t_acme).
      AshArcadic.Transaction.put_session(%Arcadic.Conn{
        base_url: "http://127.0.0.1:41478",
        database: "t_acme",
        auth: {"root", "pw"},
        session_id: "s1"
      })

      changeset = %Ash.Changeset{resource: TxContextRes, to_tenant: "other"}
      assert {:error, :cross_database_transaction} = DL.write_conn(TxContextRes, changeset)
    end

    test "with NO marker, write_conn is the exact passthrough it was before" do
      changeset = %Ash.Changeset{resource: TxContextRes, to_tenant: "acme"}

      assert {:ok, %Arcadic.Conn{database: "t_acme", session_id: nil}} =
               DL.write_conn(TxContextRes, changeset)
    end

    test "a blank context tenant returns Ash's tenant-required error" do
      changeset = %Ash.Changeset{resource: TxContextRes}

      for database <- [nil, ""] do
        query = %AshArcadic.Query{resource: TxContextRes, database: database}

        assert {:error, %Ash.Error.Invalid.TenantRequired{resource: TxContextRes}} =
                 DL.run_query(query, TxContextRes)

        assert {:error, %Ash.Error.Invalid.TenantRequired{resource: TxContextRes}} =
                 DL.update_query(query, changeset, TxContextRes, %{})

        assert {:error, %Ash.Error.Invalid.TenantRequired{resource: TxContextRes}} =
                 DL.destroy_query(query, changeset, TxContextRes, %{})
      end
    end
  end

  test "a lock read requires an enclosing Ash transaction" do
    alias AshArcadic.DataLayer, as: DL

    resource = AshArcadic.Test.Basic
    query = DL.resource_to_query(resource, nil)
    assert {:ok, locked} = DL.lock(query, :for_update, resource)

    assert {:error, %AshArcadic.Errors.QueryFailed{reason: reason}} =
             DL.run_query(locked, resource)

    assert reason == "for_update requires an active Ash transaction"
  end

  describe "transaction callbacks" do
    alias AshArcadic.DataLayer, as: DL
    alias AshArcadic.Test.CrudPerson

    setup do
      on_exit(fn -> AshArcadic.Transaction.clear() end)
      :ok
    end

    test "can?/2 advertises :transact" do
      assert DL.can?(CrudPerson, :transact)
    end

    test "in_transaction?/1 reflects the marker" do
      refute DL.in_transaction?(CrudPerson)
      AshArcadic.Transaction.begin_marker()
      assert DL.in_transaction?(CrudPerson)
    end

    test "transaction/4 returns {:ok, result} for a fun that opens no session" do
      assert {:ok, :done} = DL.transaction(CrudPerson, fn -> :done end)
      refute AshArcadic.Transaction.in_transaction?()
    end

    test "rollback/2 inside transaction/4 returns {:error, reason} and clears the marker" do
      result = DL.transaction(CrudPerson, fn -> DL.rollback(CrudPerson, :abort) end)
      assert result == {:error, :abort}
      refute AshArcadic.Transaction.in_transaction?()
    end

    test "a raising fun propagates and still clears the marker" do
      assert_raise RuntimeError, "boom", fn ->
        DL.transaction(CrudPerson, fn -> raise "boom" end)
      end

      refute AshArcadic.Transaction.in_transaction?()
    end

    test "a nested transaction/4 JOINs the outer (no second boundary)" do
      result =
        DL.transaction(CrudPerson, fn ->
          assert AshArcadic.Transaction.in_transaction?()
          {:ok, inner} = DL.transaction(CrudPerson, fn -> :inner end)
          inner
        end)

      assert result == {:ok, :inner}
    end
  end

  # The [:ash_arcadic, :transaction, :stop] span carries the result tag from
  # transaction_result_tag/1 — the ONLY place the :commit/:rollback/:error outcomes are
  # observable. :error (commit-failure) can only be forced with the StubTransport, and
  # Tasks 5/6 are integration (no way to force a real commit failure), so this is its home.
  describe "transaction/4 telemetry span" do
    alias AshArcadic.DataLayer, as: DL
    alias AshArcadic.Test.CrudPerson

    setup do
      ref = :telemetry_test.attach_event_handlers(self(), [[:ash_arcadic, :transaction, :stop]])
      on_exit(fn -> :telemetry.detach(ref) end)
      on_exit(fn -> AshArcadic.Transaction.clear() end)
      %{ref: ref}
    end

    test "a committing transaction emits result: :commit", %{ref: ref} do
      assert {:ok, :done} = DL.transaction(CrudPerson, fn -> :done end)

      assert_received {[:ash_arcadic, :transaction, :stop], ^ref, _measurements,
                       %{result: :commit, in_transaction?: true}}
    end

    test "a rolled-back transaction emits result: :rollback", %{ref: ref} do
      assert {:error, :abort} =
               DL.transaction(CrudPerson, fn -> DL.rollback(CrudPerson, :abort) end)

      assert_received {[:ash_arcadic, :transaction, :stop], ^ref, _measurements,
                       %{result: :rollback}}
    end

    test "a commit-failure transaction emits result: :error (stub-forced)", %{ref: ref} do
      on_exit(fn -> Process.delete(:stub_commit_result) end)
      Process.put(:stub_commit_result, {:error, %Arcadic.Error{reason: :server_error}})

      stub_base =
        Arcadic.connect("http://127.0.0.1:41478", "t_a",
          auth: {"root", "pw"},
          transport: AshArcadic.Test.StubTransport
        )

      # The fun opens its OWN stub session via resolve_conn (run/1 has set the marker), so
      # run/1's commit_if_open commits the stub session → the forced commit failure surfaces
      # as {:error, :transaction_commit_failed}. Asserting that tuple proves the :error branch
      # was reached (a no-session run would return {:ok, :done} and tag :commit).
      result =
        DL.transaction(CrudPerson, fn ->
          {:ok, _session} = AshArcadic.Transaction.resolve_conn(stub_base, :write)
          :done
        end)

      assert result == {:error, :transaction_commit_failed}

      assert_received {[:ash_arcadic, :transaction, :stop], ^ref, _measurements,
                       %{result: :error}}
    end
  end

  describe "run/1 — commit / rollback / reraise / cleanup" do
    setup do
      base =
        Arcadic.connect("http://127.0.0.1:41478", "t_a",
          auth: {"root", "pw"},
          transport: AshArcadic.Test.StubTransport
        )

      %{base: base}
    end

    test "normal return with an opened session commits and returns {:ok, result}", %{base: base} do
      result =
        AshArcadic.Transaction.run(fn ->
          {:ok, _} = AshArcadic.Transaction.resolve_conn(base, :write)
          :done
        end)

      assert result == {:ok, :done}
      assert_received {:stub_transport, :begin}
      assert_received {:stub_transport, :commit}
      refute_received {:stub_transport, :rollback}
      refute AshArcadic.Transaction.in_transaction?()
    end

    test "rollback_throw rolls back the session and returns {:error, reason}", %{base: base} do
      result =
        AshArcadic.Transaction.run(fn ->
          {:ok, _} = AshArcadic.Transaction.resolve_conn(base, :write)
          AshArcadic.Transaction.rollback_throw(:abort)
        end)

      assert result == {:error, :abort}
      assert_received {:stub_transport, :rollback}
      refute_received {:stub_transport, :commit}
      refute AshArcadic.Transaction.in_transaction?()
    end

    test "a raising fun rolls back and reraises; marker still cleared", %{base: base} do
      assert_raise RuntimeError, "boom", fn ->
        AshArcadic.Transaction.run(fn ->
          {:ok, _} = AshArcadic.Transaction.resolve_conn(base, :write)
          raise "boom"
        end)
      end

      assert_received {:stub_transport, :rollback}
      refute_received {:stub_transport, :commit}
      refute AshArcadic.Transaction.in_transaction?()
    end

    # F4 (probe-verified 2026-07-05, live ArcadeDB): a failed commit (MVCC
    # ConcurrentModificationException → HTTP 503 "Please retry") leaves the session STILL
    # OPEN server-side (a read in it returns 200); run/1 must roll it back to free it (rollback
    # returns 204), else it leaks until idle expiry. Non-vacuous: without the commit-failure
    # rollback, no {:stub_transport, :rollback} is received.
    test "a failing commit rolls back the still-open session and maps to :transaction_commit_failed",
         %{base: base} do
      on_exit(fn -> Process.delete(:stub_commit_result) end)
      Process.put(:stub_commit_result, {:error, %Arcadic.Error{reason: :server_error}})

      result =
        AshArcadic.Transaction.run(fn ->
          {:ok, _} = AshArcadic.Transaction.resolve_conn(base, :write)
          :done
        end)

      assert result == {:error, :transaction_commit_failed}
      assert_received {:stub_transport, :commit}
      assert_received {:stub_transport, :rollback}
      refute AshArcadic.Transaction.in_transaction?()
    end

    test "commit distinguishes a confirmed duplicate from a taken name", %{base: base} do
      for reason <- [:duplicate_key, :already_exists] do
        Process.put(:stub_commit_result, {:error, %Arcadic.Error{reason: reason}})

        assert {:error, error} =
                 Transaction.run(fn ->
                   assert {:ok, _} = Transaction.resolve_conn(base, :write)
                   :staged
                 end)

        case reason do
          :duplicate_key ->
            assert %InvalidChanges{message: "ArcadeDB error (duplicate_key)", value: nil} = error

          :already_exists ->
            assert %BackendFailed{
                     operation: "ArcadeDB transaction commit",
                     reason: "ArcadeDB error (already_exists)"
                   } = error
        end

        assert_received {:stub_transport, :commit}
        assert_received {:stub_transport, :rollback}
      end
    end

    test "an unconfirmed commit surfaces its verdict without trying the transaction again", %{
      base: base
    } do
      driver_error = %Arcadic.TransportError{reason: :outcome_unknown}
      Process.put(:stub_commit_result, {:error, driver_error})

      assert {:error,
              %BackendFailed{
                operation: "ArcadeDB transaction commit",
                reason: "ArcadeDB transport error (outcome_unknown)"
              }} =
               Transaction.run(fn ->
                 assert {:ok, _} = Transaction.resolve_conn(base, :write)
                 :staged
               end)

      assert_received {:stub_transport, :begin}
      assert_received {:stub_transport, :commit}
      refute_received {:stub_transport, _}
      refute Transaction.in_transaction?()
    end

    # If the commit-failure cleanup rollback ALSO fails, run/1 logs value-free (never the
    # db-bearing message) and still returns :transaction_commit_failed (the commit error wins).
    test "a session statement conflict aborts the whole transaction without exposing the error",
         %{
           base: base
         } do
      result =
        Transaction.run(fn ->
          assert {:ok, session} = Transaction.resolve_conn(base, :write)

          Transaction.reject_conflict(
            {:error, %Arcadic.Error{reason: :concurrent_modification, message: "private value"}},
            session
          )
        end)

      assert {:error, %AshArcadic.Errors.TransactionConflict{} = error} = result
      refute Exception.message(error) =~ "private value"
      assert_received {:stub_transport, :rollback}
      refute_received {:stub_transport, :commit}
    end

    test "a failing commit whose cleanup rollback also fails logs value-free, still returns :transaction_commit_failed",
         %{base: base} do
      on_exit(fn ->
        Process.delete(:stub_commit_result)
        Process.delete(:stub_rollback_result)
      end)

      Process.put(:stub_commit_result, {:error, %Arcadic.Error{reason: :server_error}})

      Process.put(
        :stub_rollback_result,
        {:error,
         %Arcadic.Error{reason: :server_error, message: "rollback failed on db SENTINEL_CF_9z"}}
      )

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert {:error, :transaction_commit_failed} =
                   AshArcadic.Transaction.run(fn ->
                     {:ok, _} = AshArcadic.Transaction.resolve_conn(base, :write)
                     :done
                   end)
        end)

      assert_received {:stub_transport, :rollback}
      assert log =~ "rollback failed"
      refute log =~ "SENTINEL_CF_9z"
    end

    test "an unexpected exit rolls back the session and propagates; marker still cleared", %{
      base: base
    } do
      reason =
        catch_exit(
          AshArcadic.Transaction.run(fn ->
            {:ok, _} = AshArcadic.Transaction.resolve_conn(base, :write)
            exit(:boom)
          end)
        )

      assert reason == :boom
      assert_received {:stub_transport, :rollback}
      refute_received {:stub_transport, :commit}
      refute AshArcadic.Transaction.in_transaction?()
    end

    test "a fun that opens no session commits nothing and returns {:ok, result}" do
      assert {:ok, 42} = AshArcadic.Transaction.run(fn -> 42 end)
      refute_received {:stub_transport, :begin}
      refute_received {:stub_transport, :commit}
    end

    # spec §4 / decision #8: on the RESCUE unwind, a rollback failure is LOGGED value-free
    # while the ORIGINAL exception is never masked. Non-vacuous: the sentinel db name rides
    # in the failing rollback's %Arcadic.Error{}.message and must NOT reach the log (Rule 4).
    test "a rollback FAILURE ({:error,_}) during a raising unwind logs value-free, never masks",
         %{base: base} do
      on_exit(fn -> Process.delete(:stub_rollback_result) end)

      Process.put(
        :stub_rollback_result,
        {:error,
         %Arcadic.Error{reason: :server_error, message: "rollback failed on db SENTINEL_RBK_9f3z"}}
      )

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert_raise RuntimeError, "boom", fn ->
            AshArcadic.Transaction.run(fn ->
              {:ok, _} = AshArcadic.Transaction.resolve_conn(base, :write)
              raise "boom"
            end)
          end
        end)

      assert_received {:stub_transport, :rollback}
      assert log =~ "rollback failed"
      refute log =~ "SENTINEL_RBK_9f3z"
      refute AshArcadic.Transaction.in_transaction?()
    end

    # F5: a rollback that RAISES during unwind must be caught + logged value-free and must
    # NOT replace/mask the original exception. Non-vacuous against the pre-fix code, where
    # the raise inside the rescue arm propagates and masks "boom".
    test "a rollback that RAISES during a raising unwind is caught, logged value-free, never masks",
         %{base: base} do
      on_exit(fn -> Process.delete(:stub_rollback_result) end)
      Process.put(:stub_rollback_result, :raise)

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert_raise RuntimeError, "boom", fn ->
            AshArcadic.Transaction.run(fn ->
              {:ok, _} = AshArcadic.Transaction.resolve_conn(base, :write)
              raise "boom"
            end)
          end
        end)

      assert_received {:stub_transport, :rollback}
      assert log =~ "rollback"
      refute log =~ "SENTINEL_RBK_RAISE"
      refute AshArcadic.Transaction.in_transaction?()
    end

    # A rollback failure on the deliberate rollback_throw path is also logged value-free,
    # and still returns {:error, reason} (the user's reason is preserved).
    test "a rollback FAILURE on the rollback_throw path logs value-free, still returns {:error, reason}",
         %{base: base} do
      on_exit(fn -> Process.delete(:stub_rollback_result) end)

      Process.put(
        :stub_rollback_result,
        {:error,
         %Arcadic.Error{reason: :server_error, message: "rollback failed on db SENTINEL_RBK2_x"}}
      )

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert {:error, :abort} =
                   AshArcadic.Transaction.run(fn ->
                     {:ok, _} = AshArcadic.Transaction.resolve_conn(base, :write)
                     AshArcadic.Transaction.rollback_throw(:abort)
                   end)
        end)

      assert log =~ "rollback failed"
      refute log =~ "SENTINEL_RBK2_x"
    end
  end
end
