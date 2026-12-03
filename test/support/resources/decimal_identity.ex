# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Test.DecimalIdentity do
  @moduledoc false
  use Ash.Resource, domain: AshArcadic.Test.Domain, data_layer: AshArcadic.DataLayer

  arcade do
    client AshArcadic.Test.IntegrationClient
    label :DecimalIdentity

    edge :link do
      label :DecimalIdentityLink
      destination __MODULE__
      properties weight: :decimal
      identity [:weight]
    end
  end

  attributes do
    attribute :id, :decimal, primary_key?: true, allow_nil?: false, public?: true
    attribute :scope, :string, public?: true
    attribute :name, :string, public?: true
  end

  multitenancy do
    strategy :attribute
    attribute :scope
  end

  relationships do
    has_many :links, __MODULE__ do
      manual {AshArcadic.ManualRelationships.Traverse,
              edge_label: :DecimalIdentityLink, max_depth: 1}
    end
  end

  actions do
    default_accept [:id, :name]
    defaults [:read, :create]

    create :upsert do
      upsert? true
    end

    update :link do
      require_atomic? false
      argument :destination, :decimal, allow_nil?: false
      argument :weight, :decimal, allow_nil?: false
      change {AshArcadic.Changes.CreateEdge, edge: :link, to: :destination}
    end

    update :unlink do
      require_atomic? false
      argument :destination, :decimal, allow_nil?: false
      argument :weight, :decimal, allow_nil?: false
      change {AshArcadic.Changes.DestroyEdge, edge: :link, to: :destination}
    end
  end
end
