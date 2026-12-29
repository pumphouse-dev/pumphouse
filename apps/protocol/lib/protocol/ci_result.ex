defmodule Protocol.CiResult do
  @moduledoc "How a CI run ended. The outcomes come from GitHub's status for each job, not from project code."
  use Protocol.Message

  message do
    field :commit, Types.commit()
    field :check, {:enum, [:success, :failure, :cancelled, :skipped]}
    field :image, {:enum, [:success, :failure, :cancelled, :skipped]}
    field :publish, {:enum, [:success, :failure, :cancelled, :skipped]}
    field :digest, Types.digest(), optional: true
  end

  def passed?(%__MODULE__{check: :success, image: :success, publish: :success, digest: digest})
      when is_binary(digest),
      do: true

  def passed?(%__MODULE__{}), do: false
end
