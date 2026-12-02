# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Integration.AtomicUpdateTest do
  use AshArcadic.Test.IntegrationCase

  import Ash.Expr, only: [expr: 1]

  alias Ash.Error.Changes.StaleRecord
  alias AshArcadic.DataLayer
  alias AshArcadic.Errors.UpdateFailed

  defmodule Document do
    use Ash.Resource,
      domain: AshArcadic.Integration.AtomicUpdateTest.Domain,
      data_layer: AshArcadic.DataLayer

    arcade do
      client(AshArcadic.Test.IntegrationClient)
      label(:AtomicUpdateDocument)
      sensitive([:secret])
      skip([:virtual])
    end

    multitenancy do
      strategy :attribute
      attribute :tenant_id
    end

    attributes do
      attribute :id, :string, primary_key?: true, allow_nil?: false
      attribute :tenant_id, :string
      attribute :count, :integer, source: :stored_count
      attribute :title, :string
      attribute :flagged, :boolean
      attribute :secret, :binary
      attribute :blob, :binary
      attribute :virtual, :string
    end

    actions do
      default_accept [:id, :count, :title, :flagged, :secret, :blob]
      defaults [:create, :read]

      update :update do
        primary? true
        require_atomic? false
        atomic_upgrade? false
      end
    end
  end

  defmodule Domain do
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      resource Document
    end
  end

  test "an increment reads the current stored value even when the input record is old" do
    original = create("increment")

    changeset =
      original
      |> Ash.Changeset.for_update(:update)
      |> Ash.Changeset.atomic_update(:count, expr(count + 1))

    assert Ash.update!(changeset).count == 11
    assert Ash.update!(changeset).count == 12
    assert reload("increment").count == 12
  end

  test "a string concat uses the stored string and returns the persisted result" do
    updated =
      "concat"
      |> create()
      |> Ash.Changeset.for_update(:update)
      |> Ash.Changeset.atomic_update(:title, expr(title <> " revised"))
      |> Ash.update!()

    assert updated.title == "draft revised"
    assert reload("concat").title == "draft revised"
  end

  test "a boolean predicate and an increment read the same stored row alongside static changes" do
    updated =
      "mixed"
      |> create()
      |> Ash.Changeset.for_update(:update, %{title: "published", count: 99})
      |> Ash.Changeset.atomic_update(:flagged, expr(count == 10 and title == "draft"))
      |> Ash.Changeset.atomic_update(:count, expr(count + 1))
      |> Ash.update!()

    assert %{flagged: true, count: 11, title: "published"} = updated
    assert %{flagged: true, count: 11, title: "published"} = reload("mixed")
  end

  test "the changeset filter guards the atomic write and rejects a stale retry" do
    changeset =
      "filtered"
      |> create()
      |> Ash.Changeset.for_update(:update)
      |> Ash.Changeset.filter(count: 10)
      |> Ash.Changeset.atomic_update(:count, expr(count + 5))

    assert Ash.update!(changeset).count == 15
    assert {:error, %Ash.Error.Invalid{errors: [%StaleRecord{} | _]}} = Ash.update(changeset)
    assert reload("filtered").count == 15
  end

  test "an atomic update only matches the same-PK row in its tenant" do
    create("shared", "south", %{count: 70})
    create("shared")

    updated =
      Document
      |> struct(id: "shared", count: 0)
      |> Ash.Changeset.for_update(:update, %{}, tenant: "north")
      |> Ash.Changeset.atomic_update(:count, expr(count + 3))
      |> Ash.update!()

    assert updated.count == 13
    assert reload("shared").count == 13
    assert reload("shared", "south").count == 70
  end

  for target <- [:tenant_id, :secret, :blob, :virtual] do
    test "refuses an atomic SET targeting #{target} without exposing the operand" do
      target = unquote(target)
      id = Atom.to_string(target)
      sentinel = "atomic-operand-must-stay-private"

      changeset =
        id
        |> create()
        |> Ash.Changeset.for_update(:update, %{count: 99})
        |> Ash.Changeset.filter(tenant_id: "north")
        |> Ash.Changeset.atomic_update(target, {:atomic, expr(title <> ^sentinel)})

      assert {:error, %UpdateFailed{reason: "unsupported atomic/static change"} = error} =
               DataLayer.update(Document, changeset)

      refute inspect(error) =~ sentinel
      assert %{count: 10, title: "draft", tenant_id: "north"} = reload(id)
    end
  end

  test "refuses a static discriminator SET without exposing the proposed tenant" do
    proposed_tenant = "proposed-tenant-must-stay-private"

    changeset =
      "static-discriminator"
      |> create()
      |> Ash.Changeset.for_update(:update)
      |> Ash.Changeset.force_change_attribute(:tenant_id, proposed_tenant)
      |> Ash.Changeset.filter(tenant_id: "north")

    assert {:error, %UpdateFailed{reason: "unsupported atomic/static change"} = error} =
             DataLayer.update(Document, changeset)

    refute inspect(error) =~ proposed_tenant
    assert reload("static-discriminator").tenant_id == "north"
  end

  test "the parameter gate rejects invalid UTF-8 in an atomic RHS before writing" do
    bad = <<0xFF, 0xFE>>

    changeset =
      "poison"
      |> create()
      |> Ash.Changeset.for_update(:update, %{count: 99})
      |> Ash.Changeset.filter(tenant_id: "north")
      |> Ash.Changeset.atomic_update(:title, {:atomic, expr(title <> ^bad)})

    assert {:error, %UpdateFailed{} = error} = DataLayer.update(Document, changeset)
    assert error.reason =~ ~r/attribute "param\d+" is not JSON-encodable/
    refute inspect(error) =~ "255"
    refute inspect(error) =~ "0xFF"
    assert %{count: 10, title: "draft"} = reload("poison")
  end

  defp create(id, tenant \\ "north", attrs \\ %{}) do
    Ash.create!(Document, Map.merge(%{id: id, count: 10, title: "draft"}, attrs), tenant: tenant)
  end

  defp reload(id, tenant \\ "north"), do: Ash.get!(Document, id, tenant: tenant)
end
