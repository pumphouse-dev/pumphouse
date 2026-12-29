defmodule Controller.RoleTest do
  use ExUnit.Case, async: true

  @role Path.expand("../../../infra/platform/controller_role.json", __DIR__)

  @manage ~w(create delete get list patch)
  @fixed %{
    {"cluster", "namespaces"} => @manage,
    {"cluster", "pods"} => ~w(list),
    {"cluster", "resourcequotas"} => @manage,
    {"cluster", "services"} => @manage,
    {"cluster", "deployments"} => @manage,
    {"cluster", "networkpolicies"} => @manage,
    {"runs", "pods"} => @manage,
    {"edge", "configmaps"} => ~w(get patch)
  }

  test "the controller's role matches the fixed list" do
    role = @role |> File.read!() |> JSON.decode!()

    granted =
      for {scope, rules} <- role, rule <- rules, resource <- rule["resources"], into: %{} do
        {{scope, resource}, Enum.sort(rule["verbs"])}
      end

    assert granted == @fixed
    assert [%{"resourceNames" => ["routes"]}] = role["edge"]
  end
end
