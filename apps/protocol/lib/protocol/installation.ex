defmodule Protocol.Installation do
  @moduledoc "What the owner's commands can read about the app."
  use Protocol.Message

  message do
    field :healthy, :boolean
    field :active_runs, {:integer, 0..100_000}
    field :projects, {:list, {:message, Protocol.Installation.Project}, 1000}
  end
end

defmodule Protocol.Installation.Project do
  @moduledoc "One project's progress, with anything that is waiting on the cluster."
  use Protocol.Message

  message do
    field :name, Types.project()
    field :state, {:enum, [:creating, :active, :deleting]}
    field :unhealthy_previews, {:list, {:format, 6, ~r/\A[0-9]{4,6}\z/}, 1000}
    field :unhealthy_sites, {:list, {:enum, [:staging, :production]}, 2}
    field :error, Types.error(), optional: true
  end
end

defmodule Protocol.InstallationUpdate do
  @moduledoc """
  Tells the app that it is going offline, so that it stops every run and starts no more until it
  restarts, or that it is coming back, so that whatever had not finished counts as failed.
  """
  use Protocol.Message

  message do
    field :state, {:enum, [:going_offline, :coming_back]}
  end
end
