defmodule Controller.Status do
  @moduledoc "Turns what Kubernetes says about pods and deployments into the few states that the app knows."

  def sandbox(nil), do: :missing

  def sandbox(%{"status" => %{"phase" => phase} = status}) when phase in ["Pending", "Running"],
    do: if(condition(status, "Ready") == "True", do: :ready, else: :pending)

  def sandbox(%{}), do: :ended

  def runner(nil), do: :missing
  def runner(%{"status" => %{"phase" => "Pending"}}), do: :pending
  def runner(%{"status" => %{"phase" => "Running"}}), do: :running
  def runner(%{}), do: :ended

  @doc "Says why a run's pod has not started, so that a long wait does not look like a failure. People read it as it is."
  def waiting_for(_role, nil), do: nil

  def waiting_for(role, %{"status" => status}) when role in [:sandbox, :runner] do
    cond do
      condition(status, "Ready") == "True" ->
        nil

      condition(status, "PodScheduled") != "True" ->
        "The #{role} is waiting for a new node, which can take a few minutes."

      true ->
        "The #{role}'s container is starting."
    end
  end

  @doc "A site is healthy only when every pod that answers runs the exact image that was asked for."
  def site(_deployment, _pods, _wanted, 0), do: {:asleep, nil}
  def site(nil, _pods, _wanted, _replicas), do: {:pending, nil}

  def site(%{"metadata" => metadata, "status" => status}, pods, wanted, replicas)
      when is_integer(replicas) do
    current =
      metadata["annotations"]["template"] == wanted.deployment and
        status["observedGeneration"] == metadata["generation"]

    cond do
      not current ->
        {:pending, nil}

      Enum.all?(
        ["updatedReplicas", "availableReplicas", "replicas"],
        &(status[&1] == replicas)
      ) ->
        {:healthy, nil}

      error = Enum.find_value(pods, &pod_error(&1, wanted.pod)) ->
        {:failed, error}

      condition(status, "Progressing") == "False" ->
        {:failed, "The site did not become healthy. Its health check never passed."}

      true ->
        {:pending, nil}
    end
  end

  # One failed start can have a passing cause, so a container has to fail more than once.
  defp pod_error(%{"metadata" => metadata, "status" => status}, template) do
    with true <- metadata["annotations"]["template"] == template,
         %{} = container <- List.first(status["containerStatuses"] || []) do
      waiting = container["state"]["waiting"] || %{}
      ended = container["lastState"]["terminated"] || %{}

      cond do
        waiting["reason"] in ["ImagePullBackOff", "InvalidImageName"] ->
          "The image could not be pulled. #{waiting["message"]}"

        container["restartCount"] >= 3 and not container["ready"] ->
          "The container stopped with status #{ended["exitCode"]}.\n#{ended["message"]}"

        true ->
          nil
      end
    else
      _ -> nil
    end
  end

  defp condition(status, type) do
    Enum.find_value(
      status["conditions"] || [],
      &if(&1["type"] == type, do: &1["status"])
    )
  end
end
