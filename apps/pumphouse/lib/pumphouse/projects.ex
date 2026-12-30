defmodule Pumphouse.Projects do
  @moduledoc "Creating, listing, and deleting projects."
  import Ecto.Query
  import Pumphouse.Accounts.Actor, only: [is_developer: 1]
  alias Pumphouse.Accounts.Actor
  alias Pumphouse.{Config, Events, History, Repo, Runs, Secret}
  alias Pumphouse.Projects.{Create, Delete, Limits, Project, UpgradeWorkflow}

  # `app`, `new`, and `www` have other uses, and `pumphouse` is this repo's name in the same organization.
  @reserved ~w(app new www pumphouse api admin mail status placeholder marketing)

  def list, do: Repo.all(from p in Project, order_by: p.name)
  def get(name) when is_binary(name), do: Repo.get_by(Project, name: name)

  def repo(%Project{github_repo_id: id, name: name}) when is_integer(id),
    do: %{id: id, name: name}

  def full_name(%Project{name: name}), do: "#{Config.get().organization}/#{name}"

  def name_error(name) when is_binary(name) do
    cond do
      not Protocol.Types.project?(name) ->
        "Use 3 to 40 lowercase letters, digits, and single hyphens. Start with a letter and do not end with a hyphen."

      name in @reserved ->
        "This name is reserved."

      Repo.exists?(from p in Project, where: p.name == ^name) ->
        "A project already has this name."

      true ->
        nil
    end
  end

  def create(%Actor{role: :owner, person: person}, name) when is_binary(name) do
    case name_error(name) do
      nil ->
        {:ok, project} =
          Repo.transact(fn ->
            project =
              Repo.insert!(%Project{
                name: name,
                state: :creating,
                nonce: Secret.generate(),
                limits: %Limits{}
              })

            History.add(project.id, "Created the project", person_id: person.id)
            Oban.insert!(Create.new(%{project_id: project.id}))
            {:ok, project}
          end)

        Events.project_changed(project.id)
        {:ok, project}

      error ->
        {:error, error}
    end
  end

  def create(%Actor{}, _name), do: {:error, :forbidden}

  @doc "Starts deleting a project. The person must type its name."
  def delete(%Actor{role: :owner}, %Project{name: name} = project, name),
    do: start_deleting(project)

  def delete(%Actor{role: :owner}, %Project{}, _other), do: {:error, "The name does not match."}
  def delete(%Actor{}, %Project{}, _name), do: {:error, :forbidden}

  @doc "The owner's `make destroy` arrives without a person, and has already proved who sent it."
  def delete_for_owner_command(%Project{name: name} = project, name), do: start_deleting(project)
  def delete_for_owner_command(%Project{}, _other), do: {:error, "The name does not match."}

  defp start_deleting(%Project{} = project) do
    Repo.transact(fn ->
      Repo.update_all(from(p in Project, where: p.id == ^project.id),
        set: [state: :deleting, error: nil]
      )

      Runs.end_all(
        from(r in Runs.Run, where: r.project_id == ^project.id),
        :stopped,
        "The project is being deleted."
      )

      Oban.insert!(Delete.new(%{project_id: project.id}))
      {:ok, :deleting}
    end)

    Events.project_changed(project.id)
    :ok
  end

  def set_error(%Project{id: id}, error) when is_binary(error) or is_nil(error) do
    Repo.update_all(from(p in Project, where: p.id == ^id), set: [error: error])
    Events.project_changed(id)
  end

  @doc "Moves every project to the accepted version of the shared workflow. Runs each time the app starts."
  def upgrade_workflows do
    version = Config.get().accepted_workflow

    for id <-
          Repo.all(
            from p in Project,
              where: p.state == :active and p.workflow_version != ^version,
              select: p.id
          ) do
      Oban.insert!(UpgradeWorkflow.new(%{project_id: id}))
    end

    :ok
  end

  def spent_this_month(%Project{id: id}) do
    month = DateTime.new!(Date.beginning_of_month(Date.utc_today()), ~T[00:00:00.000000])

    Repo.one(
      from c in Runs.ModelCost,
        where: c.project_id == ^id and c.inserted_at >= ^month,
        select: coalesce(sum(c.microdollars), 0)
    )
  end

  def limits(%Project{id: id}), do: Repo.get_by!(Limits, project_id: id)

  @doc "Changes a project's limits. Runs that are active go on, and the next model call or queued run meets the new ones."
  def set_limits(
        %Actor{role: :owner, person: person},
        %Project{id: id} = project,
        %{monthly_microdollars: _, active_runs: _, site_size: _, replicas: _} = new
      ) do
    {:ok, _} =
      Repo.transact(fn ->
        before = limits(project)

        changes =
          for field <- [:monthly_microdollars, :active_runs, :site_size, :replicas],
              Map.fetch!(before, field) != Map.fetch!(new, field),
              do:
                "#{limit_name(field)} from #{limit_value(field, Map.fetch!(before, field))} " <>
                  "to #{limit_value(field, Map.fetch!(new, field))}"

        if changes != [] do
          Repo.update_all(from(l in Limits, where: l.project_id == ^id), set: Map.to_list(new))

          History.add(id, "Changed the limits",
            person_id: person.id,
            detail: Enum.join(changes, "\n")
          )
        end

        {:ok, changes}
      end)

    Events.project_changed(id)
    :ok
  end

  def set_limits(%Actor{}, %Project{}, _limits), do: {:error, :forbidden}

  defp limit_name(:monthly_microdollars), do: "Monthly spending"
  defp limit_name(:active_runs), do: "Active runs"
  defp limit_name(:site_size), do: "Site size"
  defp limit_name(:replicas), do: "Production copies"

  defp limit_value(:monthly_microdollars, value), do: "$" <> dollars(value)
  defp limit_value(:active_runs, value), do: Integer.to_string(value)
  defp limit_value(:replicas, value), do: Integer.to_string(value)
  defp limit_value(:site_size, value), do: value |> Atom.to_string() |> String.replace("_", " ")

  def dollars(microdollars) when is_integer(microdollars),
    do: :erlang.float_to_binary(microdollars / 1_000_000, decimals: 2)

  def budget_left?(%Project{} = project),
    do: spent_this_month(project) < limits(project).monthly_microdollars

  def can_act?(%Actor{role: role}) when is_developer(role), do: true
  def can_act?(%Actor{}), do: false
end
