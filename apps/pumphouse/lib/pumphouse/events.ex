defmodule Pumphouse.Events do
  @moduledoc "Tells open pages that something changed. Pages then read the new state from the database."

  def subscribe(topic) when is_binary(topic),
    do: Phoenix.PubSub.subscribe(Pumphouse.PubSub, topic)

  def projects, do: "projects"
  def inbox, do: "inbox"
  def project(id) when is_integer(id), do: "project:#{id}"
  def change(id) when is_integer(id), do: "change:#{id}"
  def run(id) when is_integer(id), do: "run:#{id}"

  def project_changed(id) when is_integer(id) do
    broadcast(projects(), :changed)
    broadcast(inbox(), :changed)
    broadcast(project(id), :changed)
  end

  def change_changed(project_id, change_id)
      when is_integer(project_id) and is_integer(change_id) do
    broadcast(project(project_id), :changed)
    broadcast(inbox(), :changed)
    broadcast(change(change_id), :changed)
  end

  def run_events(run_id, events) when is_integer(run_id) and is_list(events),
    do: broadcast(run(run_id), {:run_events, events})

  defp broadcast(topic, message), do: Phoenix.PubSub.broadcast(Pumphouse.PubSub, topic, message)
end
