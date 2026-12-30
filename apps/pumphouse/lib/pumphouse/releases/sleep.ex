defmodule Pumphouse.Releases.Sleep do
  @moduledoc """
  Puts previews and staging sites to sleep a day after they were last deployed or woken. Nothing
  records visits, so they can neither wake a site nor keep it awake.
  """
  import Ecto.Query
  import Pumphouse.Accounts.Actor, only: [is_developer: 1]
  alias Pumphouse.Accounts.Actor
  alias Pumphouse.{Events, History, Repo}
  alias Pumphouse.Releases.Environment

  @hours 24
  @sleepers [:preview, :staging]
  @running [:pending, :healthy, :failed]

  @doc "Puts every site to sleep whose time is up."
  def tick(%DateTime{} = now \\ DateTime.utc_now()) do
    limit = DateTime.add(now, -@hours, :hour)

    due =
      Repo.all(
        from e in Environment,
          where:
            e.kind in @sleepers and e.state in @running and not e.asleep and
              not is_nil(e.digest) and e.woken_at <= ^limit
      )

    for %Environment{} = site <- due do
      # Someone may have woken it or deployed to it in the meantime.
      query =
        from e in Environment,
          where: e.id == ^site.id and e.woken_at == ^site.woken_at and e.state in @running

      Repo.update_all(query, set: [asleep: true])
      changed(site)
    end

    :ok
  end

  def wake(%Actor{role: role, person: person}, %Environment{kind: kind} = site)
      when is_developer(role) and kind in @sleepers do
    {:ok, woken?} =
      Repo.transact(fn ->
        query =
          from e in Environment, where: e.id == ^site.id and e.asleep and e.state in @running

        fields = [asleep: false, state: :pending, error: nil, woken_at: DateTime.utc_now()]
        {count, _} = Repo.update_all(query, set: fields)

        if count == 1,
          do:
            History.add(site.project_id, "Woke #{name(kind)}",
              change_id: site.change_id,
              person_id: person.id
            )

        {:ok, count == 1}
      end)

    changed(site)
    if woken?, do: :ok, else: {:error, "The site is already awake."}
  end

  def wake(%Actor{}, %Environment{}), do: {:error, :forbidden}

  defp name(:preview), do: "the preview"
  defp name(:staging), do: "staging"

  defp changed(%Environment{change_id: nil, project_id: id}), do: Events.project_changed(id)

  defp changed(%Environment{change_id: change_id, project_id: id}),
    do: Events.change_changed(id, change_id)
end
