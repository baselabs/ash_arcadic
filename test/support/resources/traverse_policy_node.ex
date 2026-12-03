# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Test.TraversePolicyNode do
  @moduledoc false
  use Ash.Resource,
    domain: AshArcadic.Test.Domain,
    data_layer: AshArcadic.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  require Ash.Query

  arcade do
    client(AshArcadic.Test.IntegrationClient)
    label(:TravPolNode)
  end

  attributes do
    attribute :id, :string, primary_key?: true, allow_nil?: false, public?: true
    attribute :org_id, :string, public?: true
    attribute :name, :string, public?: true
    attribute :amount, :decimal, public?: true
    attribute :visible, :boolean, public?: true, default: true

    # Gates the stricter `:strict` read action only (default true → transparent to primary reads).
    attribute :strict_ok, :boolean, public?: true, default: true
  end

  multitenancy do
    strategy :attribute
    attribute :org_id
  end

  relationships do
    has_many :descendants, __MODULE__ do
      manual(
        {AshArcadic.ManualRelationships.Traverse,
         edge_label: :POL_PARENT_OF, direction: :outgoing, min_depth: 1, max_depth: 3}
      )
    end

    # Same traversal, but read through the stricter `:strict` action — exercises per-hop
    # authorization under a configured non-primary `read_action` (Read A must use it too).
    has_many :descendants_strict, __MODULE__ do
      read_action :strict
      read_action_arguments %{include_strict: true}

      manual(
        {AshArcadic.ManualRelationships.Traverse,
         edge_label: :POL_PARENT_OF, direction: :outgoing, min_depth: 1, max_depth: 3}
      )
    end

    # Slice-3 P2: per-source top-N. Caps each source's reachable destinations at the top-2 by
    # the relationship sort (id asc), applied POST-authorization in regroup.
    has_many :descendants_top2, __MODULE__ do
      manual(
        {AshArcadic.ManualRelationships.Traverse,
         edge_label: :POL_PARENT_OF,
         direction: :outgoing,
         min_depth: 1,
         max_depth: 3,
         per_source_limit: 2}
      )

      sort(id: :asc)
    end
  end

  aggregates do
    count :descendant_count, :descendants
    min :descendant_min, :descendants, :amount, default: Decimal.new(0)
    max :descendant_max, :descendants, :amount
    sum :descendant_sum, :descendants, :amount
    avg :descendant_avg, :descendants, :amount
  end

  policies do
    # Admin bypass so seeding/verification reads are unrestricted; the traversal load runs
    # as a non-admin actor to exercise the row filter.
    bypass actor_attribute_equals(:admin, true) do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if expr(visible == true)
    end

    # The `:strict` action additionally requires strict_ok (AND-ed with the visible policy above),
    # so it is strictly stronger than the primary `:read`.
    policy action(:strict) do
      authorize_if expr(strict_ok == true)
    end
  end

  actions do
    default_accept [:id, :amount, :org_id, :name, :visible, :strict_ok]
    defaults [:read, :create, :update, :destroy]

    read :strict do
      argument :include_strict, :boolean, allow_nil?: false
      argument :check_visibility, :boolean, public?: false, allow_nil?: false, default: true

      prepare fn query, context ->
        if context.actor && context.tenant && not is_nil(context.authorize?) &&
             Ash.Query.get_argument(query, :include_strict) &&
             Ash.Query.get_argument(query, :check_visibility) do
          query
        else
          Ash.Query.filter(query, false)
        end
      end
    end
  end
end
