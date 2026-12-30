defmodule Protocol.SiteSize do
  @moduledoc """
  How much CPU and memory each of a project's sites gets. The sizes are fixed, so the controller
  never takes an amount from the app, and each one is a ratio that Autopilot accepts as it is.
  """

  @sizes [:small, :medium, :large, :extra_large]
  def all, do: @sizes

  def millicores(:small), do: 50
  def millicores(:medium), do: 250
  def millicores(:large), do: 500
  def millicores(:extra_large), do: 1000

  def mebibytes(:small), do: 256
  def mebibytes(:medium), do: 1024
  def mebibytes(:large), do: 2048
  def mebibytes(:extra_large), do: 4096
end
