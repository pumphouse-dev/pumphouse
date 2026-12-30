defmodule Protocol.ClusterState do
  @moduledoc "What should be running in the cluster."
  use Protocol.Message

  message do
    field :projects, {:list, {:message, Protocol.ClusterState.Project}, 1000}
    field :runs, {:list, {:message, Protocol.ClusterState.Run}, 1000}
  end
end

defmodule Protocol.ClusterState.Project do
  @moduledoc "One project, and the sites that it should have."
  use Protocol.Message

  message do
    field :name, Types.project()
    field :repo_id, Types.id()
    field :deleting, :boolean
    field :size, {:enum, [:small, :medium, :large, :extra_large]}
    # Only production can have more than one pod.
    field :replicas, {:integer, 1..5}
    field :staging, {:message, Protocol.ClusterState.Site}, optional: true
    field :production, {:message, Protocol.ClusterState.Site}, optional: true
    field :previews, {:list, {:message, Protocol.ClusterState.Preview}, 1000}
    # These changes are closed, and their preview images still have to be deleted.
    field :closed, {:list, {:format, 6, ~r/\A[0-9]{4,6}\z/}, 1000}
  end
end

defmodule Protocol.ClusterState.Site do
  @moduledoc """
  A staging or production site and the exact image that it should run. The deployment's ID starts
  a new rollout even if the image is the same, and tells the app which one a report is about.
  """
  use Protocol.Message

  message do
    field :deployment, Types.id()
    field :digest, Types.digest()
    field :health_path, Types.health_path()
    field :asleep, :boolean
  end
end

defmodule Protocol.ClusterState.Preview do
  @moduledoc "A preview and the exact image that it should run."
  use Protocol.Message

  message do
    field :change, Types.change()
    field :digest, Types.digest()
    field :health_path, Types.health_path()
    field :asleep, :boolean
  end
end

defmodule Protocol.ClusterState.Run do
  @moduledoc "A run that should have a runner. A rebase needs no agent, so it has no sandbox."
  use Protocol.Message

  message do
    field :id, Types.id()
    field :project, Types.project()
    field :change, Types.change()
    field :sandbox, :boolean
  end
end

defmodule Protocol.ClusterReport do
  @moduledoc "What is running in the cluster, and whether it is healthy."
  use Protocol.Message

  message do
    field :projects, {:list, {:message, Protocol.ClusterReport.Project}, 1000}
    field :previews, {:list, {:message, Protocol.ClusterReport.Preview}, 1000}
    field :sites, {:list, {:message, Protocol.ClusterReport.Site}, 2000}
    field :runs, {:list, {:message, Protocol.ClusterReport.Run}, 1000}
  end
end

defmodule Protocol.ClusterReport.Project do
  @moduledoc "Whether a project's namespaces and image repositories are ready, or are gone."
  use Protocol.Message

  message do
    field :name, Types.project()
    field :repo_id, Types.id()
    field :state, {:enum, [:pending, :ready, :removed]}
    field :error, Types.error(), optional: true
  end
end

defmodule Protocol.ClusterReport.Preview do
  @moduledoc "How one preview is doing. A removed preview has no pods and no images."
  use Protocol.Message

  message do
    field :project, Types.project()
    field :change, Types.change()
    field :digest, Types.digest(), optional: true
    field :state, {:enum, [:pending, :healthy, :failed, :asleep, :removed]}
    field :error, Types.error(), optional: true
  end
end

defmodule Protocol.ClusterReport.Site do
  @moduledoc "How one deployment to staging or production is doing."
  use Protocol.Message

  message do
    field :project, Types.project()
    field :environment, {:enum, [:staging, :production]}
    field :deployment, Types.id()
    field :state, {:enum, [:pending, :healthy, :failed, :asleep]}
    field :error, Types.error(), optional: true
  end
end

defmodule Protocol.ClusterReport.Run do
  @moduledoc "How a run's pods are doing. The sandbox is `none` for a run that needs none."
  use Protocol.Message

  message do
    field :id, Types.id()
    field :sandbox, {:enum, [:none, :missing, :pending, :ready, :ended]}
    field :runner, {:enum, [:missing, :pending, :running, :ended]}
    field :waiting_for, {:string, 1000}, optional: true
  end
end
