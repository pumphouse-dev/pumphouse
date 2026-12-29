defmodule Cli.SwitchTest do
  use ExUnit.Case, async: true
  alias Cli.{Fake, Switch}

  defp index(log, match), do: Enum.find_index(log, match) || flunk("not found in #{inspect(log)}")
  defp ran(text), do: &match?({:run, ^text}, &1)

  for app <- [:healthy, :stopped, :failing], runs <- [0, 2] do
    test "with #{runs} active runs and an app that is #{app}, the page goes up first and everything stops" do
      {fake, world} =
        Fake.world(app: unquote(app), active_runs: unquote(runs), runs_stop_after: 3, run_pods: 4)

      assert Switch.offline(world) == :ok
      state = Fake.get(fake)
      assert state.setting == "offline"
      assert Enum.all?(state.replicas, fn {_, count} -> count == 0 end)
      assert state.run_pods == 0

      log = Fake.log(fake)
      page = index(log, &(&1 == {:setting, "offline"}))
      waited = index(log, &match?({:sleep, time} when time >= 60_000, &1))
      first_stop = index(log, &match?({:run, "kubectl scale" <> _}, &1))
      assert page < waited and waited < first_stop

      # The controller is gone before anything that it could bring back.
      gone = index(log, &match?({:run, "kubectl wait pod --all --namespace=controller" <> _}, &1))

      assert first_stop ==
               index(
                 log,
                 ran("kubectl scale deployment --all --namespace=controller --replicas=0")
               )

      assert gone <
               index(
                 log,
                 ran("kubectl scale deployment --all --namespace=p-shop-preview --replicas=0")
               )

      assert gone < index(log, ran("kubectl delete pods --all --namespace=runs"))
    end
  end

  test "runs get two minutes to stop, and no more" do
    {fake, world} = Fake.world(active_runs: 1, runs_stop_after: 1000)
    assert Switch.offline(world) == :ok
    waits = for {:sleep, 5_000} <- Fake.log(fake), do: 5_000
    assert Enum.sum(waits) == 120_000
    assert Fake.said(fake) =~ "count as interrupted"
  end

  test "coming back starts everything, and then takes the page down" do
    {fake, world} = Fake.world(setting: "offline", replicas: %{})
    assert Switch.online(world, false) == :ok
    state = Fake.get(fake)
    assert state.replicas == %{"app" => 1, "edge" => 1, "egress" => 1, "controller" => 1}
    assert List.last(for {:setting, value} <- Fake.log(fake), do: value) == "online"
    assert {:setting, "online"} == Enum.at(Fake.log(fake), -2)
  end

  test "an unhealthy app keeps the page up, and FORCE=1 removes it" do
    {fake, world} = Fake.world(setting: "offline", app: :failing, replicas: %{"controller" => 0})
    assert {:error, reason} = Switch.online(world, false)
    assert reason =~ "still up" and reason =~ "FORCE=1"
    assert Fake.get(fake).setting == "offline"
    assert Fake.get(fake).replicas["controller"] == 0

    assert Switch.online(world, true) == :ok
    assert Fake.get(fake).setting == "online"
    assert Fake.get(fake).replicas["controller"] == 1
  end

  test "without a cluster, only FORCE=1 removes the page" do
    {fake, world} = Fake.world(setting: "offline", cluster: false)
    assert {:error, _} = Switch.online(world, false)
    assert Fake.get(fake).setting == "offline"
    assert Switch.online(world, true) == :ok
  end
end
